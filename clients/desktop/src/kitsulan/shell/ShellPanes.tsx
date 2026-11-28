// SPDX-License-Identifier: AGPL-3.0-or-later
// Окна аккаунтов и сплит оболочки (Ш5.4г, Р181). Панели — ряд мест с долями ширины и ручками между
// ними; окна аккаунтов — iframe, а iframe, переставленный в DOM, перезагружается. Поэтому окна живут
// в одном слое в одном порядке, а оболочка меряет места панелей и кладёт окно поверх своего места,
// как VS Code — встроенные окна. Окно не на экране скрыто и сохраняет размер панели в фокусе: списки
// Fluxer не пересчитывают раскладку при показе. При сплите у панели шапка: чей аккаунт и «закрыть»;
// щелчок в окно или по шапке — фокус панели. Пока тащат вкладку — края области принимают её как
// «Открыть рядом».

import {frameName} from '@app/kitsulan/shell/FrameProtocol';
import styles from '@app/kitsulan/shell/ShellPanes.module.css';
import type {ShellState, Slot} from '@app/kitsulan/shell/ShellSlots';
import {shellText} from '@app/kitsulan/shell/ShellText';
import type {ShellWorkspace} from '@app/kitsulan/shell/ShellWorkspace';
import {TAB_DRAG_TYPE} from '@app/kitsulan/shell/TabStrip';
import {activeTab, type Pane} from '@kitsulan/workspace/src/WorkspaceTabs';
import {
	type DragEvent,
	type PointerEvent as ReactPointerEvent,
	useLayoutEffect,
	useRef,
	useState,
	useSyncExternalStore,
} from 'react';

/** Самая узкая панель: уже окно Fluxer переходит на телефонную раскладку и теряет смысл рядом. */
const MIN_PANE_PX = 360;

interface Rect {
	readonly left: number;
	readonly top: number;
	readonly width: number;
	readonly height: number;
}

function sameRects(a: ReadonlyMap<string, Rect>, b: ReadonlyMap<string, Rect>): boolean {
	if (a.size !== b.size) return false;
	for (const [key, rect] of a) {
		const other = b.get(key);
		if (
			other === undefined ||
			other.left !== rect.left ||
			other.top !== rect.top ||
			other.width !== rect.width ||
			other.height !== rect.height
		) {
			return false;
		}
	}
	return true;
}

function ShellFrame({
	slot,
	visible,
	rect,
	startPath,
	register,
}: {
	slot: Slot;
	visible: boolean;
	rect: Rect | undefined;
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
			style={rect === undefined ? undefined : {left: rect.left, top: rect.top, width: rect.width, height: rect.height}}
			name={initial.name}
			src={initial.src}
			title={slot.instanceName ?? 'KitsuLAN'}
			inert={!visible}
			allow="clipboard-read; clipboard-write; microphone; camera; display-capture; autoplay; fullscreen"
		/>
	);
}

interface ShellPanesProps {
	readonly slots: ShellState;
	readonly workspace: ShellWorkspace;
	/** Узкий экран: сплита нет, видно место активной вкладки. */
	readonly narrow: boolean;
	/** Вкладка, которую сейчас тащат, — края области принимают её. */
	readonly draggingTabId: string | null;
	readonly onDropTab: () => void;
	readonly startPathOf: (slotId: string) => string;
	readonly register: (id: string, frame: HTMLIFrameElement | null) => void;
}

export function ShellPanes({slots, workspace, narrow, draggingTabId, onDropTab, startPathOf, register}: ShellPanesProps) {
	const {workspace: state} = useSyncExternalStore(workspace.subscribe, workspace.snapshot);
	const area = useRef<HTMLDivElement>(null);
	const [rects, setRects] = useState<ReadonlyMap<string, Rect>>(new Map());
	const [resizing, setResizing] = useState(false);
	const [dropSide, setDropSide] = useState<'left' | 'right' | null>(null);

	const focusedSlot = activeTab(state)?.slotId ?? slots.activeId;
	const split = !narrow && state.panes.length > 1;
	const panes: ReadonlyArray<Pane> = split ? state.panes : [{slotId: focusedSlot, weight: 1}];
	const shown = new Set(panes.map((pane) => pane.slotId));
	const layoutKey = panes.map((pane) => `${pane.slotId}:${pane.weight}`).join(' ');

	// Места панелей — по меркам их тел; меняется ряд или размер — перемерить.
	useLayoutEffect(() => {
		const root = area.current;
		if (root === null) return;
		const measure = () => {
			const base = root.getBoundingClientRect();
			const next = new Map<string, Rect>();
			for (const body of root.querySelectorAll<HTMLElement>('[data-pane-body]')) {
				const rect = body.getBoundingClientRect();
				next.set(body.dataset.paneBody ?? '', {
					left: rect.left - base.left,
					top: rect.top - base.top,
					width: rect.width,
					height: rect.height,
				});
			}
			setRects((previous) => (sameRects(previous, next) ? previous : next));
		};
		measure();
		const observer = new ResizeObserver(measure);
		observer.observe(root);
		for (const body of root.querySelectorAll('[data-pane-body]')) observer.observe(body);
		return () => observer.disconnect();
	}, [layoutKey, split]);

	// Ручка между панелями `index` и `index + 1`: доли — ширинами в пикселях, не уже предела.
	const startResize = (index: number) => (event: ReactPointerEvent<HTMLDivElement>) => {
		const root = area.current;
		if (root === null) return;
		event.preventDefault();
		const sections = [...root.querySelectorAll<HTMLElement>('[data-pane]')];
		const widths = sections.map((section) => section.getBoundingClientRect().width);
		const startX = event.clientX;
		const pair = widths[index] + widths[index + 1];
		setResizing(true);
		const move = (moveEvent: PointerEvent) => {
			const left = Math.min(pair - MIN_PANE_PX, Math.max(MIN_PANE_PX, widths[index] + moveEvent.clientX - startX));
			const next = [...widths];
			next[index] = left;
			next[index + 1] = pair - left;
			workspace.setPaneWeights(next.map((width) => Math.round(width)));
		};
		const stop = () => {
			window.removeEventListener('pointermove', move);
			window.removeEventListener('pointerup', stop);
			setResizing(false);
		};
		window.addEventListener('pointermove', move);
		window.addEventListener('pointerup', stop);
	};

	const draggedTab = state.tabs.find((tab) => tab.id === draggingTabId);
	const dropZones = !narrow && draggedTab !== undefined && draggedTab.slotId !== focusedSlot;
	const dropOver = (side: 'left' | 'right') => (event: DragEvent<HTMLDivElement>) => {
		if (!event.dataTransfer.types.includes(TAB_DRAG_TYPE)) return;
		event.preventDefault();
		setDropSide(side);
	};
	const drop = (side: 'left' | 'right') => (event: DragEvent<HTMLDivElement>) => {
		const tabId = event.dataTransfer.getData(TAB_DRAG_TYPE);
		event.preventDefault();
		setDropSide(null);
		onDropTab();
		if (tabId !== '') workspace.openBeside(tabId, side);
	};

	return (
		<div className={styles.area} ref={area}>
			<div className={styles.row}>
				{panes.map((pane, index) => {
					const slot = slots.slots.find((candidate) => candidate.id === pane.slotId);
					const focused = pane.slotId === focusedSlot;
					return [
						index > 0 && (
							<div
								key={`divider-${pane.slotId}`}
								className={styles.divider}
								role="separator"
								aria-orientation="vertical"
								onPointerDown={startResize(index - 1)}
								onDoubleClick={() => workspace.setPaneWeights(panes.map(() => 1))}
							/>
						),
						<section
							key={pane.slotId}
							data-pane={pane.slotId}
							className={`${styles.pane} ${split && focused ? styles.paneFocused : ''}`}
							style={{flex: `${pane.weight} 1 0`}}
						>
							{split && (
								<header className={styles.paneBar} onPointerDown={() => workspace.focusSlot(pane.slotId)}>
									<span className={styles.paneTitle}>
										{[slot?.userName, slot?.instanceName].filter(Boolean).join(' · ')}
									</span>
									<button
										type="button"
										className={styles.paneClose}
										aria-label={shellText.closePane}
										title={shellText.closePane}
										onPointerDown={(event) => event.stopPropagation()}
										onClick={() => workspace.closePane(pane.slotId)}
									>
										<svg viewBox="0 0 256 256" aria-hidden="true">
											<path
												fill="currentColor"
												d="M208.49,191.51a12,12,0,0,1-17,17L128,145,64.49,208.49a12,12,0,0,1-17-17L111,128,47.51,64.49a12,12,0,0,1,17-17L128,111l63.51-63.52a12,12,0,0,1,17,17L145,128Z"
											/>
										</svg>
									</button>
								</header>
							)}
							<div className={styles.paneBody} data-pane-body={pane.slotId} />
						</section>,
					];
				})}
			</div>
			{slots.slots.map((slot) => (
				<ShellFrame
					key={slot.id}
					slot={slot}
					visible={shown.has(slot.id)}
					rect={rects.get(shown.has(slot.id) ? slot.id : focusedSlot)}
					startPath={startPathOf(slot.id)}
					register={register}
				/>
			))}
			{/* Тащат ручку — окна не перехватывают указатель. */}
			{resizing && <div className={styles.shield} />}
			{dropZones && (
				<div className={styles.dropZones}>
					{(['left', 'right'] as const).map((side) => (
						<div
							key={side}
							className={`${styles.dropZone} ${dropSide === side ? styles.dropZoneActive : ''}`}
							onDragOver={dropOver(side)}
							onDragLeave={() => setDropSide(null)}
							onDrop={drop(side)}
						>
							<span className={styles.dropLabel}>{side === 'left' ? shellText.dropLeft : shellText.dropRight}</span>
						</div>
					))}
				</div>
			)}
		</div>
	);
}
