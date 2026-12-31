// SPDX-License-Identifier: AGPL-3.0-or-later
// Колонка инстансов (Р108): значок инстанса со счётчиками, выбранный — с полоской, «+» — новое окно
// для входа. Порядок — перетаскиванием; убрать окно — из меню по правой кнопке. Колонка сворачивается
// в полоску у края: она разворачивает колонку и краснеет, если где-то есть упоминания.

import {ReleaseLan} from '@app/kitsulan/shell/ReleaseLan';
import styles from '@app/kitsulan/shell/InstanceColumn.module.css';
import type {ShellSlots, ShellState, Slot} from '@app/kitsulan/shell/ShellSlots';
import {shellText} from '@app/kitsulan/shell/ShellText';
import {type DragEvent, type MouseEvent, useEffect, useState} from 'react';

/** «Барсучья нора» → «БН», «Factorio» → «F». */
function initials(name: string): string {
	const words = name.trim().split(/\s+/).filter(Boolean);
	return words
		.slice(0, 2)
		.map((word) => word[0].toUpperCase())
		.join('');
}

function title(slot: Slot): string {
	if (slot.accountKey === null || slot.instanceName === null) return shellText.signIn;
	const who = slot.userName === null ? slot.instanceName : `${slot.instanceName} — ${slot.userName}`;
	return slot.mentions > 0 ? `${who}\n${shellText.mentions(slot.mentions)}` : who;
}

interface MenuState {
	readonly slotId: string;
	readonly x: number;
	readonly y: number;
}

export function InstanceColumn({
	state,
	slots,
	onAdd,
	onReselect,
}: {
	state: ShellState;
	slots: ShellSlots;
	onAdd: () => void;
	/** Щелчок по уже выбранному значку — главная этого инстанса (Р110). */
	onReselect: (id: string) => void;
}) {
	const [dragged, setDragged] = useState<string | null>(null);
	const [dropIndex, setDropIndex] = useState<number | null>(null);
	const [menu, setMenu] = useState<MenuState | null>(null);

	useEffect(() => {
		if (menu === null) return;
		const close = () => {
			setMenu(null);
		};
		window.addEventListener('pointerdown', close);
		window.addEventListener('blur', close);
		return () => {
			window.removeEventListener('pointerdown', close);
			window.removeEventListener('blur', close);
		};
	}, [menu]);

	const drop = (event: DragEvent) => {
		event.preventDefault();
		if (dragged !== null && dropIndex !== null) {
			const from = state.slots.findIndex((slot) => slot.id === dragged);
			slots.move(dragged, from < dropIndex ? dropIndex - 1 : dropIndex);
		}
		setDragged(null);
		setDropIndex(null);
	};

	if (state.collapsed) {
		const mentions = state.slots.reduce((sum, slot) => sum + slot.mentions, 0);
		return (
			<button
				type="button"
				className={`${styles.strip} ${mentions > 0 ? styles.stripMentions : ''}`}
				title={mentions > 0 ? `${shellText.expand}\n${shellText.mentions(mentions)}` : shellText.expand}
				aria-label={shellText.expand}
				aria-expanded={false}
				onClick={() => slots.setCollapsed(false)}
			/>
		);
	}

	const openMenu = (event: MouseEvent, slotId: string) => {
		event.preventDefault();
		setMenu({slotId, x: event.clientX, y: event.clientY});
	};

	return (
		<nav className={styles.column} aria-label="KitsuLAN" onDragOver={(event) => event.preventDefault()} onDrop={drop}>
			{state.slots.map((slot, index) => {
				const active = slot.id === state.activeId;
				const signedIn = slot.accountKey !== null && slot.instanceName !== null;
				const iconClass = [
					styles.icon,
					active ? styles.iconActive : '',
					signedIn && slot.iconUrl !== null ? styles.iconImage : '',
					signedIn ? '' : styles.iconPending,
				].join(' ');
				return (
					<div
						key={slot.id}
						className={`${styles.item} ${dropIndex === index && dragged !== slot.id ? styles.dropBefore : ''}`}
						draggable
						onDragStart={() => setDragged(slot.id)}
						onDragOver={(event) => {
							const box = event.currentTarget.getBoundingClientRect();
							setDropIndex(event.clientY < box.top + box.height / 2 ? index : index + 1);
						}}
						onDragEnd={() => {
							setDragged(null);
							setDropIndex(null);
						}}
					>
						<span
							className={`${styles.indicator} ${active ? styles.indicatorActive : ''}`}
							hidden={!active && !slot.unread}
						/>
						<button
							type="button"
							className={iconClass}
							style={signedIn && slot.iconUrl !== null ? {backgroundImage: `url("${slot.iconUrl}")`} : undefined}
							title={title(slot)}
							aria-current={active ? 'page' : undefined}
							onClick={() => (active ? onReselect(slot.id) : slots.activate(slot.id))}
							onContextMenu={(event) => openMenu(event, slot.id)}
						>
							{signedIn ? (slot.iconUrl === null ? initials(slot.instanceName ?? '') : null) : '…'}
						</button>
						{slot.mentions > 0 && <span className={styles.badge}>{slot.mentions > 99 ? '99+' : slot.mentions}</span>}
					</div>
				);
			})}
			<div
				className={`${styles.item} ${dropIndex === state.slots.length ? styles.dropBefore : ''}`}
				onDragOver={() => setDropIndex(state.slots.length)}
			>
				<button
					type="button"
					className={styles.add}
					title={shellText.addInstance}
					onPointerDown={(event) => event.stopPropagation()}
					onClick={onAdd}
				>
					+
				</button>
			</div>
			<ReleaseLan compact />
			<button
				type="button"
				className={styles.collapse}
				title={shellText.collapse}
				aria-label={shellText.collapse}
				aria-expanded
				onClick={() => slots.setCollapsed(true)}
			>
				‹
			</button>
			{menu !== null && (
				<div className={styles.menu} style={{left: menu.x, top: menu.y}} onPointerDown={(event) => event.stopPropagation()}>
					{state.slots.length > 1 && (
						<button
							type="button"
							className={styles.menuItem}
							onClick={() => {
								slots.remove(menu.slotId);
								setMenu(null);
							}}
						>
							{shellText.remove}
						</button>
					)}
					<button
						type="button"
						className={styles.menuItem}
						onClick={() => {
							slots.setPresentation('list');
							setMenu(null);
						}}
					>
						{shellText.asList}
					</button>
				</div>
			)}
		</nav>
	);
}
