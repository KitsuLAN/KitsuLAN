// SPDX-License-Identifier: AGPL-3.0-or-later
// Полоса вкладок оболочки (Ш5.4г, Р180): одна на все инстансы. Ярлык — значок канала или
// собеседника (нет — буквы), подпись и упоминания; подсказка — где вкладка: сообщество и инстанс.
// Щелчок выбирает, средняя кнопка и крестик закрывают (последнюю — нельзя), перетаскивание меняет
// порядок, «+» открывает главную инстанса активной вкладки. Меню вкладки и перетаскивание к краю окон —
// «Открыть рядом» (сплит, Р181). Вкладка чата в отдельном окне — с меткой окна, щелчок поднимает окно
// (Р185); «В отдельное окно» и «Вернуть из окна» — в меню (Р187). В начале полосы — наборы вкладок
// (Р190): ярлык набора в работе и меню наборов, оно же — по правому щелчку на пустом месте полосы.

import {HOME_PATH} from '@app/kitsulan/home/HomeRoutes';
import {initials} from '@app/kitsulan/home/initials';
import {countersKey, type ShellWorkspace} from '@app/kitsulan/shell/ShellWorkspace';
import type {ShellState} from '@app/kitsulan/shell/ShellSlots';
import type {ShellTabSets} from '@app/kitsulan/shell/ShellTabSets';
import {shellText} from '@app/kitsulan/shell/ShellText';
import {type MenuAt, TabSetsControl} from '@app/kitsulan/shell/TabSetsMenu';
import styles from '@app/kitsulan/shell/TabStrip.module.css';
import {canDetach, type Tab, type TabLabel} from '@kitsulan/workspace/src/WorkspaceTabs';
import {type DragEvent, useEffect, useState, useSyncExternalStore} from 'react';

/** Тип данных перетаскивания вкладки: его принимают полоса (порядок) и края окон (сплит). */
export const TAB_DRAG_TYPE = 'application/x-kitsulan-tab';

interface TabStripProps {
	readonly workspace: ShellWorkspace;
	readonly tabSets: ShellTabSets;
	readonly slots: ShellState;
	/** Узкий экран: сплита нет — нет и «Открыть рядом». */
	readonly narrow: boolean;
	readonly onDownloads?: () => void;
	/** Начали или закончили тащить вкладку — края окон принимают её. */
	readonly onDragTab: (tabId: string | null) => void;
	/** Записать наборы в аккаунт места (Р192) — это делает окно места. */
	readonly storeInAccount: (slotId: string) => void;
}

interface TabMenu {
	readonly tabId: string;
	readonly x: number;
	readonly y: number;
}

/** Адрес инстанса без схемы — пока окно не назвало инстанс. */
function hostOf(url: string | null): string | null {
	if (url === null) return null;
	try {
		return new URL(url).host;
	} catch {
		return null;
	}
}

function tooltip(tab: Tab, label: TabLabel | null, instanceName: string | null): string {
	const where = [label?.subtitle, instanceName].filter((part): part is string => Boolean(part));
	return [label?.title ?? tab.path, ...new Set(where)].join(' — ');
}

export function TabStrip({workspace, tabSets, slots, narrow, onDownloads, onDragTab, storeInAccount}: TabStripProps) {
	const {workspace: state, counters} = useSyncExternalStore(workspace.subscribe, workspace.snapshot);
	const [dropIndex, setDropIndex] = useState<number | null>(null);
	const [menu, setMenu] = useState<TabMenu | null>(null);
	const [setsMenu, setSetsMenu] = useState<MenuAt | null>(null);

	useEffect(() => {
		if (menu === null) return;
		const close = () => setMenu(null);
		const onKey = (event: KeyboardEvent) => {
			if (event.key === 'Escape') close();
		};
		window.addEventListener('pointerdown', close);
		window.addEventListener('blur', close);
		window.addEventListener('keydown', onKey);
		return () => {
			window.removeEventListener('pointerdown', close);
			window.removeEventListener('blur', close);
			window.removeEventListener('keydown', onKey);
		};
	}, [menu]);
	const severalInstances = new Set(state.tabs.map((tab) => tab.slotId)).size > 1;
	const closable = state.tabs.length > 1;
	const active = state.tabs.find((tab) => tab.id === state.activeTabId);

	const dropAt = (event: DragEvent<HTMLElement>, index: number) => {
		if (!event.dataTransfer.types.includes(TAB_DRAG_TYPE)) return;
		event.preventDefault();
		const rect = event.currentTarget.getBoundingClientRect();
		setDropIndex(event.clientX < rect.left + rect.width / 2 ? index : index + 1);
	};

	const drop = (event: DragEvent<HTMLElement>) => {
		const id = event.dataTransfer.getData(TAB_DRAG_TYPE);
		if (id === '' || dropIndex === null) return;
		event.preventDefault();
		const from = state.tabs.findIndex((tab) => tab.id === id);
		// Вставка правее себя сдвигается на одну позицию: сам ярлык из ряда уходит.
		workspace.move(id, from >= 0 && from < dropIndex ? dropIndex - 1 : dropIndex);
		setDropIndex(null);
	};

	return (
		<div
			className={styles.strip}
			role="tablist"
			aria-label={shellText.tabs}
			onDragLeave={(event) => {
				if (!event.currentTarget.contains(event.relatedTarget as Node | null)) setDropIndex(null);
			}}
			onDrop={drop}
			onContextMenu={(event) => {
				// Пустое место полосы — меню наборов; у вкладок — своё меню.
				if (event.target !== event.currentTarget) return;
				event.preventDefault();
				setMenu(null);
				setSetsMenu({x: event.clientX, y: event.clientY});
			}}
		>
			<TabSetsControl
				tabSets={tabSets}
				slots={slots}
				menu={setsMenu}
				onMenu={(at) => {
					setMenu(null);
					setSetsMenu(at);
				}}
				storeInAccount={storeInAccount}
			/>
			{state.tabs.map((tab, index) => {
				const slot = slots.slots.find((candidate) => candidate.id === tab.slotId);
				const count = counters.get(countersKey(tab.slotId, tab.path));
				const selected = tab.id === state.activeTabId;
				const detached = tab.id === state.detached;
				// В окне места никто не вошёл — вкладка зовётся «Вход — инстанс»: окно входа адреса не
				// сообщает, а прежняя подпись — от вышедшего аккаунта.
				const signedOut = slot?.accountKey === null;
				const label = signedOut ? null : tab.label;
				const instance = slot?.instanceName ?? hostOf(slot?.instanceUrl ?? null);
				const signInTitle = instance !== null ? shellText.signInTo(instance) : shellText.signIn;
				const title = signedOut ? signInTitle : (label?.title ?? shellText.loading);
				return (
					<div
						key={tab.id}
						role="tab"
						tabIndex={selected ? 0 : -1}
						aria-selected={selected}
						title={[signedOut ? title : tooltip(tab, label, slot?.instanceName ?? null), detached ? shellText.detached : null]
							.filter(Boolean)
							.join(' — ')}
						className={[
							styles.tab,
							selected ? styles.tabActive : '',
							count?.unread === true ? styles.tabUnread : '',
							detached ? styles.tabDetached : '',
							dropIndex === index ? styles.dropBefore : '',
							dropIndex === index + 1 && index === state.tabs.length - 1 ? styles.dropAfter : '',
						].join(' ')}
						draggable
						onDragStart={(event) => {
							event.dataTransfer.setData(TAB_DRAG_TYPE, tab.id);
							event.dataTransfer.effectAllowed = 'move';
							onDragTab(tab.id);
						}}
						onDragOver={(event) => dropAt(event, index)}
						onDragEnd={() => {
							setDropIndex(null);
							onDragTab(null);
						}}
						onContextMenu={(event) => {
							event.preventDefault();
							setMenu({tabId: tab.id, x: event.clientX, y: event.clientY});
						}}
						onClick={() => workspace.activate(tab.id)}
						onAuxClick={(event) => {
							if (event.button === 1 && closable) workspace.close(tab.id);
						}}
						onMouseDown={(event) => {
							// Средняя кнопка в браузере включает прокрутку — вкладке она не нужна.
							if (event.button === 1) event.preventDefault();
						}}
						onKeyDown={(event) => {
							if (event.key === 'Enter' || event.key === ' ') workspace.activate(tab.id);
						}}
					>
						<span
							className={styles.icon}
							style={label?.iconUrl ? {backgroundImage: `url("${label.iconUrl}")`} : undefined}
						>
							{/* Без картинки — буквы того, где вкладка (сообщество, инстанс), а не канала. */}
							{label?.iconUrl ? null : initials(label?.subtitle ?? label?.title ?? slot?.instanceName ?? '')}
							{severalInstances && slot && (
								<span
									className={styles.instance}
									style={slot.iconUrl ? {backgroundImage: `url("${slot.iconUrl}")`} : undefined}
								>
									{slot.iconUrl ? null : initials(slot.instanceName ?? '')}
								</span>
							)}
						</span>
						<span className={styles.title}>{title}</span>
						{detached && (
							<svg className={styles.detachedMark} viewBox="0 0 256 256" aria-label={shellText.detached}>
								<path
									fill="currentColor"
									d="M228,104a12,12,0,0,1-24,0V69l-59.51,59.51a12,12,0,0,1-17-17L187,52H152a12,12,0,0,1,0-24h64a12,12,0,0,1,12,12Zm-44,24a12,12,0,0,0-12,12v64H52V84h64a12,12,0,0,0,0-24H48A20,20,0,0,0,28,80V208a20,20,0,0,0,20,20H176a20,20,0,0,0,20-20V140A12,12,0,0,0,184,128Z"
								/>
							</svg>
						)}
						{count !== undefined && count.mentions > 0 && (
							<span className={styles.badge}>{count.mentions > 99 ? '99+' : count.mentions}</span>
						)}
						{closable && (
							<button
								type="button"
								className={styles.close}
								aria-label={shellText.closeTab}
								title={shellText.closeTab}
								onClick={(event) => {
									event.stopPropagation();
									workspace.close(tab.id);
								}}
							>
								<svg viewBox="0 0 256 256" aria-hidden="true">
									<path
										fill="currentColor"
										d="M208.49,191.51a12,12,0,0,1-17,17L128,145,64.49,208.49a12,12,0,0,1-17-17L111,128,47.51,64.49a12,12,0,0,1,17-17L128,111l63.51-63.52a12,12,0,0,1,17,17L145,128Z"
									/>
								</svg>
							</button>
						)}
					</div>
				);
			})}
			{menu !== null && (
				<TabContextMenu
					menu={menu}
					workspace={workspace}
					narrow={narrow}
					closable={closable}
					onClose={() => setMenu(null)}
				/>
			)}
			{active !== undefined && (
				<button
					type="button"
					className={styles.add}
					aria-label={shellText.newTab}
					title={shellText.newTab}
					onClick={() => workspace.open(active.slotId, HOME_PATH, true)}
				>
					<svg viewBox="0 0 256 256" aria-hidden="true">
						<path
							fill="currentColor"
							d="M228,128a12,12,0,0,1-12,12H140v76a12,12,0,0,1-24,0V140H40a12,12,0,0,1,0-24h76V40a12,12,0,0,1,24,0v76h76A12,12,0,0,1,228,128Z"
						/>
					</svg>
				</button>
			)}
			{onDownloads && (
				<button type="button" className={styles.add} title={shellText.downloads}
					aria-label={shellText.downloads} onClick={onDownloads}>
					<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2"
						strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
						<path d="M12 3v12m-5-5 5 5 5-5M4 16v4h16v-4" />
					</svg>
				</button>
			)}
		</div>
	);
}

/**
 * Меню вкладки: «Открыть рядом» — для аккаунта не в фокусе, «Закрыть панель» — если он в сплите,
 * «В отдельное окно» — для канала или беседы, когда есть что показать вместо неё (Р187).
 */
function TabContextMenu({
	menu,
	workspace,
	narrow,
	closable,
	onClose,
}: {
	menu: TabMenu;
	workspace: ShellWorkspace;
	narrow: boolean;
	closable: boolean;
	onClose: () => void;
}) {
	const {workspace: state} = workspace.snapshot();
	const tab = state.tabs.find((candidate) => candidate.id === menu.tabId);
	const focusedSlot = state.tabs.find((candidate) => candidate.id === state.activeTabId)?.slotId;
	if (tab === undefined) return null;
	const items: Array<{label: string; run: () => void}> = [];
	const inChats = state.chats[tab.slotId]?.some((chat) => chat.tabId === tab.id) === true;
	const inPanes = state.panes.some((pane) => pane.slotId === tab.slotId);
	// Рядом: другой аккаунт — панелью оболочки, свой — чатом в окне (Р181, Р183).
	const besideable = tab.id !== state.activeTabId && !inChats && (tab.slotId === focusedSlot || !inPanes);
	if (!narrow && besideable) {
		items.push({label: shellText.openBeside, run: () => workspace.openBeside(tab.id, 'right')});
	}
	if (!narrow && tab.id === state.detached) {
		items.push({label: shellText.attach, run: () => workspace.attachDetached()});
	} else if (!narrow && canDetach(tab) && state.tabs.length > 1) {
		items.push({label: shellText.detach, run: () => workspace.detach(tab.id)});
	}
	if (!narrow && inChats) {
		items.push({label: shellText.closePane, run: () => workspace.closeChat(tab.slotId, tab.id)});
	} else if (!narrow && inPanes) {
		items.push({label: shellText.closePane, run: () => workspace.closePane(tab.slotId)});
	}
	if (closable) items.push({label: shellText.closeTab, run: () => workspace.close(tab.id)});
	if (items.length === 0) return null;
	return (
		<div
			className={styles.menu}
			role="menu"
			style={{left: menu.x, top: menu.y}}
			onPointerDown={(event) => event.stopPropagation()}
		>
			{items.map((item) => (
				<button
					key={item.label}
					type="button"
					role="menuitem"
					className={styles.menuItem}
					onClick={() => {
						onClose();
						item.run();
					}}
				>
					{item.label}
				</button>
			))}
		</div>
	);
}
