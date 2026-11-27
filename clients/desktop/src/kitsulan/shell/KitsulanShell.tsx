// SPDX-License-Identifier: AGPL-3.0-or-later
// Оболочка KitsuLAN (Ш5.3д, Р108, Р109): колонка инстансов и по окну Fluxer на место колонки.
// Окна живут всё время — скрытые держат соединение, счётчики и уведомления; выбранное видно.
// Раскладка — дерево уровня оболочки из `@kitsulan/layout` (Р164, Р176): колонкой или, на узком
// экране и по настройке, без колонки — тогда инстансы списком под домиком в рейле окна (Р167).

import {LayoutView} from '@app/kitsulan/layout/LayoutView';
import {
	envelope,
	type FrameToShell,
	frameName,
	type ShellToFrame,
	type SlotSummary,
	unwrap,
} from '@app/kitsulan/shell/FrameProtocol';
import {AddInstanceForm, InstanceColumn} from '@app/kitsulan/shell/InstanceColumn';
import styles from '@app/kitsulan/shell/KitsulanShell.module.css';
import type {ShellRegion} from '@kitsulan/layout/src/LayoutRegions';
import defaultLayout from '@kitsulan/layout/src/default-layout.json';
import type {LayoutDocument} from '@kitsulan/layout/src/LayoutTypes';
import {resolveLevel} from '@kitsulan/layout/src/ResolveLayout';
import type {ShellSlots, ShellState, Slot} from '@app/kitsulan/shell/ShellSlots';
import {useEffect, useRef, useState, useSyncExternalStore} from 'react';

/** С какого адреса открылась вкладка: ссылку на канал или инвайт получает выбранное окно. */
const OPENED_AT = `${location.pathname}${location.search}${location.hash}`;

/** Уже этого колонка не помещается рядом с окном (порог телефона Fluxer). */
const NARROW_QUERY = '(max-width: 639px)';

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

function ShellFrame({
	slot,
	visible,
	startPath,
	register,
}: {
	slot: Slot;
	visible: boolean;
	startPath: string;
	register: (id: string, frame: HTMLIFrameElement | null) => void;
}) {
	// Имя и адрес окна задаются при создании и дальше не меняются: после входа окно само
	// переписывает своё имя, переходы внутри — его дело.
	const [initial] = useState(() => ({
		name: frameName({slotId: slot.id, accountKey: slot.accountKey, instanceUrl: slot.instanceUrl}),
		src: startPath,
	}));
	return (
		<iframe
			ref={(frame) => register(slot.id, frame)}
			className={`${styles.frame} ${visible ? '' : styles.frameHidden}`}
			name={initial.name}
			src={initial.src}
			title={slot.instanceName ?? 'KitsuLAN'}
			inert={!visible}
			allow="clipboard-read; clipboard-write; microphone; camera; display-capture; autoplay; fullscreen"
		/>
	);
}

export function KitsulanShell({slots}: {slots: ShellSlots}) {
	const state = useSyncExternalStore(slots.subscribe, slots.snapshot);
	const frames = useRef(new Map<string, HTMLIFrameElement>());
	const [startActiveId] = useState(state.activeId);
	const narrow = useNarrow();
	const listMode = narrow || state.presentation === 'list';
	const [adding, setAdding] = useState(false);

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

	useEffect(() => {
		const onMessage = (event: MessageEvent) => {
			if (event.origin !== location.origin) return;
			const message = unwrap<FrameToShell>(event.data);
			if (message === null) return;
			for (const [id, frame] of frames.current) {
				if (frame.contentWindow !== event.source) continue;
				if (message.type === 'ready') {
					post(id, {type: 'visibility', visible: id === slots.snapshot().activeId});
					post(id, slotsMessage());
				} else if (message.type === 'add-instance') {
					setAdding(true);
				} else {
					slots.receive(id, message);
				}
				return;
			}
		};
		window.addEventListener('message', onMessage);
		return () => window.removeEventListener('message', onMessage);
	});

	// Фокус — выбранному окну: Fluxer отмечает прочитанное и глушит уведомления по фокусу своего окна,
	// скрытые окна без фокуса копят непрочитанное и уведомляют. Видимость — всем окнам: скрытое
	// выгружает встроенные страницы главной (Ш5.4б).
	useEffect(() => {
		frames.current.get(state.activeId)?.focus();
		for (const id of frames.current.keys()) post(id, {type: 'visibility', visible: id === state.activeId});
	}, [state.activeId]);

	// Места и вид — всем окнам: список инстансов под домиком (Р167).
	useEffect(() => {
		const message = slotsMessage();
		for (const id of frames.current.keys()) post(id, message);
	}, [state, listMode]);

	useEffect(() => {
		if (!adding) return;
		const close = () => setAdding(false);
		window.addEventListener('pointerdown', close);
		window.addEventListener('blur', close);
		return () => {
			window.removeEventListener('pointerdown', close);
			window.removeEventListener('blur', close);
		};
	}, [adding]);

	const mentions = state.slots.reduce((sum, slot) => sum + slot.mentions, 0);
	const active = state.slots.find((slot) => slot.id === state.activeId);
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
					formFactor: listMode ? 'phone' : 'desktop',
					viewportWidth: window.innerWidth,
					screen: null,
					deltas: NO_DELTAS,
				});

	const windows = (
		<main className={styles.frames}>
			{state.slots.map((slot) => (
				<ShellFrame
					key={slot.id}
					slot={slot}
					visible={slot.id === state.activeId}
					startPath={slot.id === startActiveId ? OPENED_AT : '/'}
					register={register}
				/>
			))}
		</main>
	);

	const render = (region: string) => {
		switch (region as ShellRegion) {
			case 'instances':
				return <InstanceColumn state={state} slots={slots} onReselect={(id) => post(id, {type: 'open-home'})} />;
			case 'windows':
				return windows;
			default:
				return undefined;
		}
	};

	return (
		<div className={styles.shell}>
			{tree === null ? windows : <LayoutView box={tree} axis="column" render={render} />}
			{adding && (
				<div onPointerDown={(event) => event.stopPropagation()}>
					<AddInstanceForm
						x={16}
						y={72}
						onAdd={(instanceUrl) => {
							slots.add(instanceUrl);
							setAdding(false);
						}}
					/>
				</div>
			)}
		</div>
	);
}
