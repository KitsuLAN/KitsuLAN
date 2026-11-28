// SPDX-License-Identifier: AGPL-3.0-or-later
// Наборы вкладок в полосе (Ш5.4г, Р190–Р194): ярлык в начале полосы — имя набора в работе (без набора —
// значок), щелчок по нему или правый щелчок по пустому месту полосы — меню: наборы, «Сохранить вкладки
// как набор…», «Переименовать», «Выйти», «Удалить» (вторым щелчком), файл и аккаунты (Р192). Имя
// спрашивает форма в том же меню. Выбор файла живёт вне меню: окно выбора уводит фокус, и меню
// закрывается раньше, чем файл выбран.

import type {ShellState} from '@app/kitsulan/shell/ShellSlots';
import type {ShellTabSets} from '@app/kitsulan/shell/ShellTabSets';
import {shellText} from '@app/kitsulan/shell/ShellText';
import styles from '@app/kitsulan/shell/TabSetsMenu.module.css';
import type {ImportResult, NameCheck} from '@kitsulan/workspace/src/TabSets';
import {type FormEvent, useEffect, useRef, useState, useSyncExternalStore} from 'react';

export interface MenuAt {
	readonly x: number;
	readonly y: number;
}

interface TabSetsControlProps {
	readonly tabSets: ShellTabSets;
	readonly slots: ShellState;
	/** Меню наборов открыто здесь; `null` — закрыто. Открывают и ярлык, и правый щелчок по полосе. */
	readonly menu: MenuAt | null;
	readonly onMenu: (at: MenuAt | null) => void;
	/** Записать наборы в аккаунт места — это делает его окно. */
	readonly storeInAccount: (slotId: string) => void;
}

/** Форма имени: новый набор или переименование набора `index`. */
type NameForm = {readonly kind: 'save'} | {readonly kind: 'rename'; readonly index: number};

const NAME_PROBLEMS: Readonly<Record<Exclude<NameCheck, 'ok'>, string>> = {
	empty: shellText.nameEmpty,
	exists: shellText.nameExists,
	full: shellText.setsFull,
};

function downloadText(text: string, fileName: string): void {
	const url = URL.createObjectURL(new Blob([text], {type: 'application/json'}));
	const link = document.createElement('a');
	link.href = url;
	link.download = fileName;
	link.click();
	setTimeout(() => URL.revokeObjectURL(url), 0);
}

function importNotice(result: ImportResult | null): string {
	return result === null ? shellText.notSetsFile : shellText.imported(result.added, result.replaced, result.skipped);
}

export function TabSetsControl({tabSets, slots, menu, onMenu, storeInAccount}: TabSetsControlProps) {
	const {state, inAccounts} = useSyncExternalStore(tabSets.subscribe, tabSets.snapshot);
	const fileInput = useRef<HTMLInputElement>(null);
	const [notice, setNotice] = useState<string | null>(null);
	const active = state.active === null ? null : (state.sets[state.active] ?? null);

	useEffect(() => {
		if (notice === null) return;
		const timer = setTimeout(() => setNotice(null), 4000);
		return () => clearTimeout(timer);
	}, [notice]);

	return (
		<>
			<button
				type="button"
				className={`${styles.chip} ${active !== null ? styles.chipActive : ''}`}
				title={shellText.tabSets}
				aria-label={shellText.tabSets}
				aria-haspopup="menu"
				onClick={(event) => {
					const rect = event.currentTarget.getBoundingClientRect();
					onMenu(menu === null ? {x: rect.left, y: rect.bottom + 4} : null);
				}}
				onPointerDown={(event) => event.stopPropagation()}
			>
				<svg viewBox="0 0 256 256" aria-hidden="true">
					<path
						fill="currentColor"
						d="M230.91,172A8,8,0,0,1,228,182.91l-96,56a8,8,0,0,1-8.06,0l-96-56A8,8,0,0,1,36,169.09l92,53.65,92-53.65A8,8,0,0,1,230.91,172ZM220,121.09l-92,53.65L36,121.09A8,8,0,0,0,28,134.91l96,56a8,8,0,0,0,8.06,0l96-56A8,8,0,1,0,220,121.09ZM24,80a8,8,0,0,1,4-6.91l96-56a8,8,0,0,1,8.06,0l96,56a8,8,0,0,1,0,13.82l-96,56a8,8,0,0,1-8.06,0l-96-56A8,8,0,0,1,24,80Zm23.88,0L128,126.74,208.12,80,128,33.26Z"
					/>
				</svg>
				{active !== null && <span className={styles.chipName}>{active.name}</span>}
			</button>
			{menu !== null && (
				<TabSetsMenu
					tabSets={tabSets}
					slots={slots}
					at={menu}
					inAccounts={inAccounts}
					onClose={() => onMenu(null)}
					onImportFile={() => fileInput.current?.click()}
					onNotice={setNotice}
					storeInAccount={storeInAccount}
				/>
			)}
			<input
				ref={fileInput}
				type="file"
				accept=".json,application/json"
				hidden
				onChange={async (event) => {
					const file = event.currentTarget.files?.[0];
					event.currentTarget.value = '';
					if (file === undefined) return;
					setNotice(importNotice(tabSets.importText(await file.text())));
				}}
			/>
			{notice !== null && (
				<div className={styles.notice} role="status">
					{notice}
				</div>
			)}
		</>
	);
}

interface TabSetsMenuProps {
	readonly tabSets: ShellTabSets;
	readonly slots: ShellState;
	readonly at: MenuAt;
	readonly inAccounts: ReadonlyMap<string, ReadonlyArray<unknown>>;
	readonly onClose: () => void;
	readonly onImportFile: () => void;
	readonly onNotice: (notice: string) => void;
	readonly storeInAccount: (slotId: string) => void;
}

function TabSetsMenu({tabSets, slots, at, inAccounts, onClose, onImportFile, onNotice, storeInAccount}: TabSetsMenuProps) {
	const {state} = tabSets.snapshot();
	const [form, setForm] = useState<NameForm | null>(null);
	const [confirmDelete, setConfirmDelete] = useState(false);

	useEffect(() => {
		const onKey = (event: KeyboardEvent) => {
			if (event.key === 'Escape') onClose();
		};
		window.addEventListener('pointerdown', onClose);
		window.addEventListener('blur', onClose);
		window.addEventListener('keydown', onKey);
		return () => {
			window.removeEventListener('pointerdown', onClose);
			window.removeEventListener('blur', onClose);
			window.removeEventListener('keydown', onKey);
		};
	}, [onClose]);

	const run = (action: () => void) => () => {
		onClose();
		action();
	};
	const signedIn = slots.slots.filter((slot) => slot.accountKey !== null);
	const who = (slotId: string) => {
		const slot = slots.slots.find((candidate) => candidate.id === slotId);
		return [slot?.userName, slot?.instanceName].filter(Boolean).join(' · ');
	};

	return (
		<div
			className={styles.menu}
			role="menu"
			style={{left: at.x, top: at.y}}
			onPointerDown={(event) => event.stopPropagation()}
		>
			{form !== null ? (
				<SetNameForm
					tabSets={tabSets}
					form={form}
					initial={form.kind === 'rename' ? (state.sets[form.index]?.name ?? '') : ''}
					onDone={onClose}
				/>
			) : (
				<>
					{state.sets.length === 0 && <div className={styles.empty}>{shellText.noSets}</div>}
					{state.sets.map((set, index) => (
						<button
							key={set.name}
							type="button"
							role="menuitemradio"
							aria-checked={index === state.active}
							className={`${styles.item} ${index === state.active ? styles.itemChecked : ''}`}
							onClick={run(() => tabSets.open(index))}
						>
							{set.name}
						</button>
					))}
					<div className={styles.separator} role="separator" />
					<button type="button" role="menuitem" className={styles.item} onClick={() => setForm({kind: 'save'})}>
						{shellText.saveSet}
					</button>
					{state.active !== null && (
						<>
							<button
								type="button"
								role="menuitem"
								className={styles.item}
								onClick={() => state.active !== null && setForm({kind: 'rename', index: state.active})}
							>
								{shellText.renameSet}
							</button>
							<button type="button" role="menuitem" className={styles.item} onClick={run(() => tabSets.leave())}>
								{shellText.leaveSet}
							</button>
							<button
								type="button"
								role="menuitem"
								className={`${styles.item} ${styles.itemDanger}`}
								onClick={() => {
									if (!confirmDelete) {
										setConfirmDelete(true);
										return;
									}
									const index = state.active;
									onClose();
									if (index !== null) tabSets.remove(index);
								}}
							>
								{confirmDelete ? shellText.deleteSetConfirm : shellText.deleteSet}
							</button>
						</>
					)}
					<div className={styles.separator} role="separator" />
					{state.sets.length > 0 && (
						<button
							type="button"
							role="menuitem"
							className={styles.item}
							onClick={run(() => downloadText(tabSets.exportText(), 'kitsulan-tab-sets.json'))}
						>
							{shellText.exportSets}
						</button>
					)}
					<button type="button" role="menuitem" className={styles.item} onClick={run(onImportFile)}>
						{shellText.importSets}
					</button>
					{(state.sets.length > 0 && signedIn.length > 0) || inAccounts.size > 0 ? (
						<div className={styles.separator} role="separator" />
					) : null}
					{state.sets.length > 0 &&
						signedIn.map((slot) => (
							<button
								key={`store-${slot.id}`}
								type="button"
								role="menuitem"
								className={styles.item}
								onClick={run(() => {
									storeInAccount(slot.id);
									onNotice(shellText.storeSent);
								})}
							>
								{shellText.storeInAccount(who(slot.id))}
							</button>
						))}
					{[...inAccounts].map(([slotId, sets]) => (
						<button
							key={`load-${slotId}`}
							type="button"
							role="menuitem"
							className={styles.item}
							onClick={run(() => onNotice(importNotice(tabSets.importFromAccount(slotId))))}
						>
							{shellText.loadFromAccount(who(slotId), sets.length)}
						</button>
					))}
				</>
			)}
		</div>
	);
}

function SetNameForm({
	tabSets,
	form,
	initial,
	onDone,
}: {
	tabSets: ShellTabSets;
	form: NameForm;
	initial: string;
	onDone: () => void;
}) {
	const [name, setName] = useState(initial);
	const [problem, setProblem] = useState<string | null>(null);
	const submit = (event: FormEvent) => {
		event.preventDefault();
		const renaming = form.kind === 'rename' ? form.index : null;
		const check = tabSets.check(name, renaming);
		if (check !== 'ok') {
			setProblem(NAME_PROBLEMS[check]);
			return;
		}
		if (form.kind === 'rename') tabSets.rename(form.index, name);
		else tabSets.saveAs(name);
		onDone();
	};
	return (
		<form className={styles.form} onSubmit={submit}>
			<label className={styles.formLabel}>
				{shellText.setName}
				<input
					className={styles.formInput}
					value={name}
					maxLength={64}
					autoFocus
					onChange={(event) => {
						setName(event.currentTarget.value);
						setProblem(null);
					}}
				/>
			</label>
			{problem !== null && <p className={styles.formError}>{problem}</p>}
			<button type="submit" className={styles.formSubmit}>
				{form.kind === 'rename' ? shellText.renameSetButton : shellText.saveSetButton}
			</button>
		</form>
	);
}
