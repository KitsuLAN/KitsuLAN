// SPDX-License-Identifier: AGPL-3.0-or-later
// Инстансы списком под домиком (Р167): тонкая стрелка под домиком в рейле раскрывает вниз список мест
// оболочки — значок, инстанс, аккаунт, упоминания; выбор открывает окно этого аккаунта, «+» — форма
// адреса в оболочке. Видна, когда колонки нет: узкий экран или вид «список» на ПК; на ПК в списке —
// «Показывать колонкой». Места и вид присылает оболочка (`FrameShellSlots`).

import MobileLayout from '@app/features/ui/state/MobileLayout';
import {initials} from '@app/kitsulan/home/initials';
import {postToShell} from '@app/kitsulan/shell/FrameLink';
import FrameShellSlots from '@app/kitsulan/shell/FrameShellSlots';
import styles from '@app/kitsulan/shell/InstancesRailToggle.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {CaretDownIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';
import {useEffect, useRef, useState} from 'react';
import {createPortal} from 'react-dom';

const INSTANCES = msg({
	message: 'Instances',
	comment: 'Button under the home button of the community rail: opens the list of instances and accounts.',
});
const SIGN_IN = msg({
	message: 'Sign in to an instance',
	comment: 'Entry of the instance list for a window where nobody has signed in yet.',
});
const ADD = msg({message: '+ Add an instance', comment: 'Adds another instance to the instance list.'});
const AS_COLUMN = msg({
	message: 'Show as a column',
	comment: 'Switches the instance list back to the instance column on the left.',
});

export const InstancesRailToggle = observer(() => {
	const {i18n} = useLingui();
	const [open, setOpen] = useState(false);
	const button = useRef<HTMLButtonElement | null>(null);
	const panel = useRef<HTMLDivElement | null>(null);
	const others = FrameShellSlots.slots.filter((slot) => slot.id !== FrameShellSlots.activeId);
	const attention = others.some((slot) => slot.mentions > 0);

	useEffect(() => {
		if (!open) return;
		const close = (event: Event) => {
			const target = event.target as Node | null;
			if (target !== null && (panel.current?.contains(target) || button.current?.contains(target))) return;
			setOpen(false);
		};
		const escape = (event: KeyboardEvent) => {
			if (event.key === 'Escape') setOpen(false);
		};
		const blur = () => setOpen(false);
		window.addEventListener('pointerdown', close);
		window.addEventListener('keydown', escape);
		window.addEventListener('blur', blur);
		return () => {
			window.removeEventListener('pointerdown', close);
			window.removeEventListener('keydown', escape);
			window.removeEventListener('blur', blur);
		};
	}, [open]);

	const box = button.current?.getBoundingClientRect();
	const choose = (slotId: string) => {
		setOpen(false);
		if (slotId !== FrameShellSlots.activeId) postToShell({type: 'activate', slotId});
	};

	return (
		<>
			<button
				ref={button}
				type="button"
				className={styles.toggle}
				aria-label={i18n._(INSTANCES)}
				aria-haspopup="menu"
				aria-expanded={open}
				title={i18n._(INSTANCES)}
				onClick={() => setOpen(!open)}
				data-flx="kitsulan.rail.instances-toggle"
			>
				<CaretDownIcon weight="bold" className={open ? styles.caretOpen : styles.caret} />
				{attention && <span className={styles.attention} />}
			</button>
			{open &&
				box !== undefined &&
				createPortal(
					<div
						ref={panel}
						className={styles.panel}
						style={{top: box.bottom + 4, left: Math.max(8, box.left + 8)}}
						role="menu"
						aria-label={i18n._(INSTANCES)}
					>
						{FrameShellSlots.slots.map((slot) => {
							const active = slot.id === FrameShellSlots.activeId;
							const name = slot.instanceName ?? i18n._(SIGN_IN);
							return (
								<button
									key={slot.id}
									type="button"
									role="menuitemradio"
									aria-checked={active}
									className={active ? `${styles.item} ${styles.itemActive}` : styles.item}
									onClick={() => choose(slot.id)}
								>
									<span
										className={styles.icon}
										style={slot.iconUrl !== null ? {backgroundImage: `url("${slot.iconUrl}")`} : undefined}
									>
										{slot.iconUrl === null ? (slot.instanceName === null ? '…' : initials(slot.instanceName)) : null}
									</span>
									<span className={styles.names}>
										<span className={styles.name}>{name}</span>
										{slot.userName !== null && <span className={styles.user}>{slot.userName}</span>}
									</span>
									{slot.mentions > 0 ? (
										<span className={styles.badge}>{slot.mentions > 99 ? '99+' : slot.mentions}</span>
									) : (
										slot.unread && !active && <span className={styles.dot} />
									)}
								</button>
							);
						})}
						<div className={styles.footer}>
							<button
								type="button"
								role="menuitem"
								className={styles.action}
								onClick={() => {
									setOpen(false);
									postToShell({type: 'add-instance'});
								}}
							>
								{i18n._(ADD)}
							</button>
							{!MobileLayout.enabled && FrameShellSlots.presentation === 'list' && (
								<button
									type="button"
									role="menuitem"
									className={styles.action}
									onClick={() => {
										setOpen(false);
										postToShell({type: 'presentation', presentation: 'column'});
									}}
								>
									{i18n._(AS_COLUMN)}
								</button>
							)}
						</div>
					</div>,
					document.body,
				)}
		</>
	);
});
