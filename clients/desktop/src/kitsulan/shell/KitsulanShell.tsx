// SPDX-License-Identifier: AGPL-3.0-or-later
// Оболочка KitsuLAN (Ш5.3д, Р108, Р109): колонка инстансов и по окну Fluxer на место колонки.
// Окна живут всё время — скрытые держат соединение, счётчики и уведомления; выбранное видно.
// Раскладка — дерево уровня оболочки из `@kitsulan/layout` (Р164, Р176): колонкой или, на узком
// экране и по настройке, без колонки — тогда инстансы списком под домиком в рейле окна (Р167).
// Над окнами — вкладки из разных инстансов (Ш5.4г, Р180): видно окно места активной вкладки, выбор
// вкладки ведёт окно на её адрес; на телефоне вкладок нет (Р182). Сплит (Р181) — до трёх окон рядом,
// окна кладёт `ShellPanes`; видны окна панелей, фокус — у окна активной вкладки. Чат в отдельном окне
// (Р185) открывает окно его аккаунта — оболочка говорит какой. Пока ни в одном месте никто не вошёл
// (первый вход), оболочка — только окно входа во весь экран, без колонки и вкладок (Р189). В приложении
// Tauri месту без сервера окна нет — оболочка спрашивает адрес сервера (Р330); его же — по «Сменить
// сервер» на экране входа окна.

import {LayoutView} from '@app/kitsulan/layout/LayoutView';
import {
	envelope,
	type FrameToShell,
	type ShellToFrame,
	type SlotSummary,
	tabDigit,
	tabSetStep,
	unwrap,
} from '@app/kitsulan/shell/FrameProtocol';
import {InstanceChooser} from '@app/kitsulan/shell/InstanceChooser';
import {InstanceColumn} from '@app/kitsulan/shell/InstanceColumn';
import styles from '@app/kitsulan/shell/KitsulanShell.module.css';
import {hasInstance, type Rect, sameRects, ShellFrames, ShellPanes} from '@app/kitsulan/shell/ShellPanes';
import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';
import {ReleasePanel} from '@app/kitsulan/shell/ReleasePanel';
import shellReleases from '@app/kitsulan/shell/ShellReleases';
import shellPasskeys from '@app/kitsulan/shell/ShellPasskeys';
import {receivePerf} from '@app/kitsulan/shell/ShellPerf';
import shellShortcuts, {nativeShell} from '@app/kitsulan/shell/ShellShortcuts';
import {shellText} from '@app/kitsulan/shell/ShellText';
import type {ShellTabSets} from '@app/kitsulan/shell/ShellTabSets';
import type {ShellWorkspace} from '@app/kitsulan/shell/ShellWorkspace';
import {TabStrip} from '@app/kitsulan/shell/TabStrip';
import type {ShellRegion} from '@kitsulan/layout/src/LayoutRegions';
import defaultLayout from '@kitsulan/layout/src/default-layout.json';
import type {LayoutDocument} from '@kitsulan/layout/src/LayoutTypes';
import {resolveLevel} from '@kitsulan/layout/src/ResolveLayout';
import type {ShellSlots, ShellState, Slot} from '@app/kitsulan/shell/ShellSlots';
import {
	activeTab,
	displayedSlots,
	slotPaths,
	type Workspace,
} from '@kitsulan/workspace/src/WorkspaceTabs';
import {useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore} from 'react';

/** Уже этого колонка не помещается рядом с окном (порог телефона Fluxer). */
const NARROW_QUERY = '(max-width: 639px)';

const releaseOwner = (slot: Slot) => JSON.stringify([slot.accountKey, slot.instanceUrl]);
const releaseIdentity = (slot: Slot) => JSON.stringify([slot.accountKey, slot.instanceUrl, slot.revision]);

const SHELL_LAYOUT = (defaultLayout as LayoutDocument).shell;
const NO_DELTAS = new Map<string, number>();

function useNarrow(): boolean {
	const [narrow, setNarrow] = useState(() => window.matchMedia(NARROW_QUERY).matches);
	useEffect(() => {
		const query = window.matchMedia(NARROW_QUERY);
		const update = () => setNarrow(query.matches);
		query.addEventListener('change', update);
		return () => query.removeEventListener('change', update);
	}, []);
	return narrow;
}

function summaries(state: ShellState): ReadonlyArray<SlotSummary> {
	return state.slots.map(({id, instanceName, userName, iconUrl, mentions, unread}) => ({
		id,
		instanceName,
		userName,
		iconUrl,
		mentions,
		unread,
	}));
}

/** Чаты рядом в окне места — адреса вкладок и доли; нет — пусто. */
function chatPanes(workspace: Workspace, slotId: string): Array<{path: string; weight: number}> {
	return (workspace.chats[slotId] ?? []).flatMap((chat) => {
		const tab = workspace.tabs.find((candidate) => candidate.id === chat.tabId);
		return tab === undefined ? [] : [{path: tab.path, weight: chat.weight}];
	});
}

export function KitsulanShell({
	slots,
	workspace,
	tabSets,
}: {
	slots: ShellSlots;
	workspace: ShellWorkspace;
	tabSets: ShellTabSets;
}) {
	const state = useSyncExternalStore(slots.subscribe, slots.snapshot);
	const {workspace: tabs} = useSyncExternalStore(workspace.subscribe, workspace.snapshot);
	const frames = useRef(new Map<string, HTMLIFrameElement>());
	/** С какого адреса стартовало окно места: на `ready` его догоняет выбранная до того вкладка. */
	const startedAt = useRef(new Map<string, string>());
	/** Адреса вкладок, о которых окно места уже знает. */
	const watched = useRef(new Map<string, string>());
	/** Чаты рядом, о которых окно места уже знает. */
	const sentChats = useRef(new Map<string, string>());
	/** Чат в отдельном окне, о котором окно места уже знает. */
	const sentPopout = useRef(new Map<string, string | null>());
	const narrow = useNarrow();
	const listMode = narrow || state.presentation === 'list';
	const signedIn = state.slots.some((slot) => slot.accountKey !== null);
	const [centerSlot, setCenterSlot] = useState<string | null>(null);
	const [adding, setAdding] = useState(false);
	/** Место, которому выбирают другой сервер по «Сменить сервер» в его окне. */
	const [choosing, setChoosing] = useState<string | null>(null);
	const [draggingTabId, setDraggingTabId] = useState<string | null>(null);
	/** Корень оболочки и места панелей от него: окна живут вне дерева раскладки (`ShellFrames`). */
	const shellRef = useRef<HTMLDivElement>(null);
	const [rects, setRects] = useState<ReadonlyMap<string, Rect>>(new Map());
	// Видны окна панелей сплита (на телефоне сплита нет — только место активной вкладки).
	const displayed = narrow ? [state.activeId] : displayedSlots(tabs);
	const displayedKey = displayed.join(' ');

	const post = (id: string, message: ShellToFrame) =>
		frames.current.get(id)?.contentWindow?.postMessage(envelope(message), location.origin);

	const slotsMessage = (): ShellToFrame => {
		const current = slots.snapshot();
		return {
			type: 'slots',
			slots: summaries(current),
			activeId: current.activeId,
			presentation: current.presentation,
			listMode,
		};
	};

	const register = (id: string, frame: HTMLIFrameElement | null) => {
		if (frame === null) frames.current.delete(id);
		else frames.current.set(id, frame);
	};

	// Сочетания вне фокуса — в оболочке Tauri (Ш7в): нажатия от движка — окну их места.
	useEffect(() => shellShortcuts.start((id, message) => post(id, message)), []);
	const shortcutsStatus = useSyncExternalStore(shellShortcuts.subscribe, shellShortcuts.snapshot);
	const slotIdsKey = state.slots.map((slot) => slot.id).join(' ');
	useEffect(() => {
		const slots = new Set(slotIdsKey.split(' '));
		shellShortcuts.retain(slots);
	}, [slotIdsKey]);
	useLayoutEffect(() => {
		shellReleases.initialize(getProtectedLocalStorage());
		shellReleases.retain(
			new Map(state.slots.map((slot) => [slot.id, releaseIdentity(slot)])),
			new Map(state.slots.map((slot) => [slot.id, releaseOwner(slot)])),
		);
		shellReleases.setVisible(new Set(displayed));
	}, [state.slots, displayedKey]);
	useEffect(() => {
		if (!nativeShell) return;
		const tick = () => shellReleases.tick();
		const timer = window.setInterval(tick, 1000);
		window.addEventListener('focus', tick);
		const releaseQueue = () => shellReleases.shutdown();
		window.addEventListener('pagehide', releaseQueue);
		return () => {
			window.clearInterval(timer);
			window.removeEventListener('focus', tick);
			window.removeEventListener('pagehide', releaseQueue);
		};
	}, []);

	useEffect(() => {
		const onMessage = (event: MessageEvent) => {
			if (event.origin !== location.origin) return;
			const message = unwrap<FrameToShell>(event.data);
			if (message === null) return;
			for (const [id, frame] of frames.current) {
				if (frame.contentWindow !== event.source) continue;
				if (shellShortcuts.receive(id, message)) return;
				if (message.type === 'download-release' || message.type === 'cancel-release') {
					const owner = slots.snapshot().slots.find((slot) => slot.id === id);
					if (owner) shellReleases.receive(id, message, post, displayedRef.current.includes(id), releaseIdentity(owner));
					return;
				}
				if (shellPasskeys.receive(id, message, post)) return;
				if (receivePerf(message)) return;
				if (message.type === 'ready') {
					shellShortcuts.ready(id);
					post(id, {type: 'visibility', visible: displayedRef.current.includes(id)});
					post(id, slotsMessage());
					const paths = slotPaths(workspace.snapshot().workspace, id);
					watched.current.set(id, JSON.stringify(paths));
					post(id, {type: 'watch-paths', paths});
					const panes = chatPanes(workspace.snapshot().workspace, id);
					sentChats.current.set(id, JSON.stringify(panes));
					post(id, {type: 'chats', panes});
					const popout = workspace.detachedPathOf(id);
					sentPopout.current.set(id, popout);
					post(id, {type: 'popout', path: popout});
					const own = workspace.startPathOf(id);
					if (startedAt.current.has(id) && own !== startedAt.current.get(id)) post(id, {type: 'navigate', path: own});
				} else if (message.type === 'add-instance') {
					setAdding(true);
				} else if (message.type === 'change-instance') {
					setChoosing(id);
				} else if (message.type === 'tab-set-key') {
					tabSets.step(message.step);
				} else if (message.type === 'account-tab-sets') {
					tabSets.accountReported(id, message.json);
				} else if (!workspace.receive(id, message)) {
					// Вышли из аккаунта — его наборов окно больше не знает.
					if (message.type === 'signed-out') tabSets.accountReported(id, null);
					slots.receive(id, message);
					if (message.type === 'identity') {
						const owner = slots.snapshot().slots.find((slot) => slot.id === id);
						if (owner?.accountKey && owner.instanceUrl) shellReleases.identify(id, releaseIdentity(owner), releaseOwner(owner));
					}
				}
				return;
			}
		};
		window.addEventListener('message', onMessage);
		return () => window.removeEventListener('message', onMessage);
	});

	// Фокус — окну активной вкладки: Fluxer отмечает прочитанное и глушит уведомления по фокусу своего
	// окна, остальные копят непрочитанное и уведомляют — и в соседней панели сплита. Видимость — всем
	// окнам: скрытое выгружает встроенные страницы главной (Ш5.4б).
	const displayedRef = useRef(displayed);
	displayedRef.current = displayed;
	useEffect(() => {
		frames.current.get(state.activeId)?.focus();
	}, [state.activeId]);
	useEffect(() => {
		for (const id of frames.current.keys()) post(id, {type: 'visibility', visible: displayed.includes(id)});
	}, [displayedKey]);

	// Окно места показывает свою вкладку: выбрали другую, закрыли или вынесли его вкладку — окно
	// переходит на адрес своей, если оно сейчас не там.
	useEffect(() => {
		for (const id of frames.current.keys()) {
			const own = tabs.tabs.find((tab) => tab.id === tabs.frameTabs[id]);
			const route = workspace.routeOf(id);
			if (own !== undefined && route !== null && route !== own.path) post(id, {type: 'navigate', path: own.path});
		}
	}, [tabs]);

	// Адресная строка — адрес активной вкладки, как в браузере: перезагрузка возвращает её же, а
	// скопированный адрес ведёт на открытый канал.
	const current = activeTab(tabs);
	const downloadSlot = current?.slotId ?? state.activeId;
	const toggleCenter = () => setCenterSlot((slot) => slot === downloadSlot ? null : downloadSlot);
	useEffect(() => {
		if (current !== null && `${location.pathname}${location.search}` !== current.path)
			history.replaceState(history.state, '', current.path);
	}, [current?.id, current?.path]);

	// Окну — адреса его вкладок: оно присылает подписи и счётчики.
	useEffect(() => {
		for (const id of frames.current.keys()) {
			const paths = slotPaths(tabs, id);
			const key = JSON.stringify(paths);
			if (watched.current.get(id) === key) continue;
			watched.current.set(id, key);
			post(id, {type: 'watch-paths', paths});
		}
	}, [tabs]);

	// Окну — его чаты рядом (Р183).
	useEffect(() => {
		for (const id of frames.current.keys()) {
			const panes = chatPanes(tabs, id);
			const key = JSON.stringify(panes);
			if (sentChats.current.get(id) === key) continue;
			sentChats.current.set(id, key);
			post(id, {type: 'chats', panes});
		}
	}, [tabs]);

	// Окну — его чат в отдельном окне (Р185) и просьбы поднять это окно.
	useEffect(() => {
		for (const id of frames.current.keys()) {
			const path = workspace.detachedPathOf(id);
			if (sentPopout.current.get(id) === path) continue;
			sentPopout.current.set(id, path);
			post(id, {type: 'popout', path});
		}
	}, [tabs]);
	useEffect(() => workspace.onRaise((id) => post(id, {type: 'popout-raise'})), []);

	// Alt+1…9 и Ctrl+Alt+стрелки (наборы, Р194), когда фокус в самой оболочке (полоса вкладок, колонка);
	// из окон их пересылают окна.
	useEffect(() => {
		const onKey = (event: KeyboardEvent) => {
			if (narrow) return;
			const digit = tabDigit(event);
			const step = digit === null ? tabSetStep(event) : null;
			if (digit !== null) workspace.activateDigit(digit);
			else if (step !== null) tabSets.step(step);
			else return;
			event.preventDefault();
		};
		window.addEventListener('keydown', onKey);
		return () => window.removeEventListener('keydown', onKey);
	}, [narrow]);

	// Места и вид — всем окнам: список инстансов под домиком (Р167).
	useEffect(() => {
		const message = slotsMessage();
		for (const id of frames.current.keys()) post(id, message);
	}, [state, listMode]);

	const mentions = state.slots.reduce((sum, slot) => sum + slot.mentions, 0);
	const active = state.slots.find((slot) => slot.id === state.activeId);
	// Адрес сервера спрашиваем у места, которое попросило, или у выбранного места без сервера (Р330).
	const chooserSlot =
		state.slots.find((slot) => slot.id === choosing) ??
		(active !== undefined && !hasInstance(active) ? active : undefined);
	const unread = state.slots.some((slot) => slot.unread);
	useEffect(() => {
		const name = active?.instanceName ?? 'KitsuLAN';
		document.title = mentions > 0 ? `(${mentions}) ${name}` : name;
	}, [mentions, active?.instanceName]);

	// Значок приложения общий на адрес: окна его не трогают, оболочка ставит сумму упоминаний,
	// без упоминаний — точку, если где-то есть непрочитанное.
	useEffect(() => {
		if (!('setAppBadge' in navigator)) return;
		const badge = mentions > 0 ? navigator.setAppBadge(mentions) : unread ? navigator.setAppBadge() : navigator.clearAppBadge();
		badge.catch(() => {});
	}, [mentions, unread]);

	const tree =
		SHELL_LAYOUT === null
			? null
			: resolveLevel(SHELL_LAYOUT, {
					formFactor: narrow ? 'phone' : 'desktop',
					viewportWidth: window.innerWidth,
					screen: state.presentation,
					deltas: NO_DELTAS,
				});

	const startPathOf = (slotId: string): string => {
		if (!startedAt.current.has(slotId)) startedAt.current.set(slotId, workspace.startPathOf(slotId));
		return startedAt.current.get(slotId) ?? '/';
	};

	const windows = (
		<main className={styles.frames}>
			<ShellPanes
				slots={state}
				workspace={workspace}
				narrow={narrow}
				draggingTabId={draggingTabId}
				onDropTab={() => setDraggingTabId(null)}
				origin={() => shellRef.current}
				onRects={(next) => setRects((previous) => (sameRects(previous, next) ? previous : next))}
			/>
		</main>
	);

	const render = (region: string) => {
		switch (region as ShellRegion) {
			case 'instances':
				return <InstanceColumn onAdd={() => setAdding(true)} state={state} slots={slots} onReselect={(id) => post(id, {type: 'open-home'})} />;
			case 'tabs':
				return (
					<TabStrip
						workspace={workspace}
						tabSets={tabSets}
						slots={state}
						narrow={narrow}
						onDownloads={nativeShell ? toggleCenter : undefined}
						onDragTab={setDraggingTabId}
						storeInAccount={(slotId) => post(slotId, {type: 'store-tab-sets', json: tabSets.accountPayload()})}
					/>
				);
			case 'windows':
				return windows;
			default:
				return undefined;
		}
	};

	return (
		<div className={styles.shell} ref={shellRef}>
			{tree === null || !signedIn ? windows : <LayoutView box={tree} axis="column" render={render} />}
			<ShellFrames
				slots={state}
				shown={new Set(displayed)}
				focusedSlot={current?.slotId ?? state.activeId}
				rects={rects}
				startPathOf={startPathOf}
				register={register}
			/>
			<ReleasePanel key={downloadSlot} slot={downloadSlot} center={centerSlot === downloadSlot} toggle={toggleCenter} />
			{shortcutsStatus?.hookError === 'permission' && (
				<div className={styles.inputMonitoring} role="status">
					<span>{shellText.inputMonitoring}</span>
					<button
						type="button"
						className={styles.inputMonitoringButton}
						onClick={() => shellShortcuts.openSettings()}
					>
						{shellText.openSettings}
					</button>
				</div>
			)}
			{chooserSlot !== undefined && (
				<InstanceChooser
					key={`${chooserSlot.id}:${chooserSlot.revision}`}
					initial={chooserSlot.instanceUrl}
					onChoose={(instanceUrl) => {
						slots.setInstance(chooserSlot.id, instanceUrl);
						setChoosing(null);
					}}
					onCancel={hasInstance(chooserSlot) ? () => setChoosing(null) : null}
				/>
			)}
			{adding && (
				<InstanceChooser
					initial={null}
					onChoose={(instanceUrl) => {
						slots.add(instanceUrl);
						setAdding(false);
					}}
					onCancel={() => setAdding(false)}
				/>
			)}
		</div>
	);
}
