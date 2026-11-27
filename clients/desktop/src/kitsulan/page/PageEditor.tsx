// SPDX-License-Identifier: AGPL-3.0-or-later
// Правка страницы на месте (Ш5.4а, Ш5.4в2, Р113, Р116, Р170) — общая для главной инстанса и лобби
// сообщества: блоки — содержимое, ширина, кому показывать (где можно), порядок перетаскиванием;
// общие виды — текст, ссылки, встроенная страница с проверкой адреса до сохранения. Виды места и
// поля над блоками (визитка, объявление) даёт место. Сохраняется страница целиком против версии, с
// которой началась правка: её изменили — «обновите и правьте заново».

import {Button} from '@app/features/ui/button/Button';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {checkEmbed} from '@app/kitsulan/page/EmbedBlock';
import styles from '@app/kitsulan/page/PageEditor.module.css';
import {create} from '@bufbuild/protobuf';
import {Code, ConnectError} from '@connectrpc/connect';
import {
	Audience,
	type Block,
	BlockSchema,
	BlockWidth,
	EmbedBlockSchema,
	LinkSchema,
	LinksBlockSchema,
	TextBlockSchema,
} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import type {MessageDescriptor} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {type DragEvent, type ReactNode, useState} from 'react';

const SAVE = msg({message: 'Save'});
const CANCEL = msg({message: 'Cancel'});
const DELETE = msg({message: 'Delete'});
const FULL = msg({message: 'Full width', comment: 'Width option of an instance home page block.'});
const HALF = msg({message: 'Half width', comment: 'Width option of an instance home page block.'});
const TO_EVERYONE = msg({message: 'Shown to everyone', comment: 'Audience option of an instance home page block.'});
const TO_NEWCOMERS = msg({
	message: 'Shown to newcomers',
	comment: 'Audience option of an instance home page block: only people who have not dismissed the welcome yet.',
});
export const ADD_TEXT = msg({message: '+ Text', comment: 'Adds a text block to the instance home page.'});
export const ADD_LINKS = msg({message: '+ Links', comment: 'Adds a block of links to the instance home page.'});
export const ADD_EMBED = msg({
	message: '+ Embedded page',
	comment: 'Adds a block with a page of another site (a calculator, a map) to the instance home page.',
});
const EMBED_URL = msg({
	message: 'https://… page of another site',
	comment: 'Placeholder of the address of an embedded page on the instance home page.',
});
const EMBED_TITLE = msg({
	message: 'Caption (optional)',
	comment: 'Placeholder of the caption of an embedded page on the instance home page.',
});
const EMBED_HEIGHT = msg({message: 'Height, px', comment: 'Height of an embedded page on the instance home page.'});
const EMBED_HOST = msg({
	message: 'People load it from {host} with a click; that site sees their IP address.',
	comment: 'Hint under the address of an embedded page in the instance home page editor.',
});
const EMBED_BAD_ADDRESS = msg({
	message: 'Only https addresses, without a login and password.',
	comment: 'Error under the address of an embedded page in the instance home page editor.',
});
const EMBED_OWN_DOMAIN = msg({
	message: 'Pages from the domain of the client or the instance cannot be embedded.',
	comment: 'Error under the address of an embedded page in the instance home page editor.',
});
/** Пределы контракта (`page.v1.EmbedBlock`). */
const EMBED_HEIGHTS = {min: 240, max: 1600, default: 720};
const ADD_LINK = msg({message: 'Add a link', comment: 'Adds one more link to a links block of the instance home page.'});
const LINK_TITLE = msg({message: 'Link title', comment: 'Placeholder of a link title on the instance home page.'});
const LINK_URL = msg({message: 'https://…', comment: 'Placeholder of a link address on the instance home page.'});
const DRAG = msg({message: 'Drag to reorder', comment: 'Handle of an instance home page block.'});

export interface EditorItem {
	/** Ключ для React: id блока или временный — у нового блока id выдаст сервер. */
	readonly key: string;
	readonly block: Block;
}

/** Кнопка «+ вид блока» места; `max` — сколько таких блоков можно на странице. */
export interface BlockAdd {
	readonly label: MessageDescriptor;
	readonly kind: () => Block['kind'];
	readonly max?: number;
}

interface PageEditorProps {
	/** Блоки, с которых начинается правка; id 0 — новые. */
	readonly initial: ReadonlyArray<Block>;
	readonly adds: ReadonlyArray<BlockAdd>;
	/** Выбор «кому показывать» (на главной; в лобби — всем, Р172). */
	readonly audience: boolean;
	/** Поля места над блоками: визитка, объявление. */
	readonly header?: ReactNode;
	/** Правка вида, который знает только место; `undefined` — общий вид. */
	readonly kindEditor?: (block: Block, onChange: (block: Block) => void) => ReactNode | undefined;
	/** Сохранить страницу целиком; `ConnectError` с `Aborted` — страницу изменили. */
	readonly save: (blocks: Array<Block>) => Promise<void>;
	readonly conflict: MessageDescriptor;
	readonly reload: MessageDescriptor;
	readonly onClose: () => void;
}

function newBlock(kind: Block['kind']): EditorItem {
	return {
		key: crypto.randomUUID(),
		block: create(BlockSchema, {width: BlockWidth.FULL, audience: Audience.EVERYONE, kind}),
	};
}

function CommonKindEditor({block, onChange}: {block: Block; onChange: (block: Block) => void}) {
	const {i18n} = useLingui();
	const kind = block.kind;
	switch (kind.case) {
		case 'text':
			return (
				<textarea
					className={styles.textarea}
					value={kind.value.markdown}
					maxLength={4000}
					rows={4}
					onChange={(event) =>
						onChange({
							...block,
							kind: {case: 'text', value: create(TextBlockSchema, {markdown: event.target.value})},
						})
					}
				/>
			);
		case 'links': {
			const links = kind.value.links;
			const setLinks = (next: typeof links) =>
				onChange({...block, kind: {case: 'links', value: create(LinksBlockSchema, {links: next})}});
			return (
				<div className={styles.links}>
					{links.map((link, index) => (
						// Строки ссылок без своих id — ключ по месту.
						<div key={index} className={styles.linkRow}>
							<input
								className={styles.input}
								value={link.title}
								maxLength={100}
								placeholder={i18n._(LINK_TITLE)}
								onChange={(event) =>
									setLinks(links.map((l, i) => (i === index ? {...l, title: event.target.value} : l)))
								}
							/>
							<input
								className={styles.input}
								value={link.url}
								maxLength={2000}
								placeholder={i18n._(LINK_URL)}
								onChange={(event) =>
									setLinks(links.map((l, i) => (i === index ? {...l, url: event.target.value} : l)))
								}
							/>
							<button
								type="button"
								className={styles.remove}
								aria-label={i18n._(DELETE)}
								onClick={() => setLinks(links.filter((_, i) => i !== index))}
							>
								×
							</button>
						</div>
					))}
					{links.length < 20 && (
						<button
							type="button"
							className={styles.addInline}
							onClick={() => setLinks([...links, create(LinkSchema, {})])}
						>
							{i18n._(ADD_LINK)}
						</button>
					)}
				</div>
			);
		}
		case 'embed': {
			const embed = kind.value;
			const set = (patch: Partial<typeof embed>) =>
				onChange({...block, kind: {case: 'embed', value: create(EmbedBlockSchema, {...embed, ...patch})}});
			const check = checkEmbed(embed.url);
			return (
				<div className={styles.links}>
					<input
						className={styles.input}
						value={embed.url}
						maxLength={2000}
						placeholder={i18n._(EMBED_URL)}
						onChange={(event) => set({url: event.target.value.trim()})}
					/>
					{embed.url !== '' && (
						<p className={check.ok ? styles.hint : styles.hintError}>
							{check.ok
								? i18n._(EMBED_HOST, {host: check.url.hostname})
								: i18n._(check.reason === 'address' ? EMBED_BAD_ADDRESS : EMBED_OWN_DOMAIN)}
						</p>
					)}
					<div className={styles.linkRow}>
						<input
							className={styles.input}
							value={embed.title}
							maxLength={100}
							placeholder={i18n._(EMBED_TITLE)}
							onChange={(event) => set({title: event.target.value})}
						/>
						<input
							className={styles.input}
							type="number"
							min={EMBED_HEIGHTS.min}
							max={EMBED_HEIGHTS.max}
							step={20}
							value={embed.height || ''}
							placeholder={String(EMBED_HEIGHTS.default)}
							aria-label={i18n._(EMBED_HEIGHT)}
							title={i18n._(EMBED_HEIGHT)}
							onChange={(event) => set({height: Number(event.target.value) || 0})}
						/>
					</div>
				</div>
			);
		}
		default:
			return null;
	}
}

export const PageEditor = observer(
	({initial, adds, audience, header, kindEditor, save, conflict, reload, onClose}: PageEditorProps) => {
		const {i18n} = useLingui();
		const [draft, setDraft] = useState<Array<EditorItem>>(() =>
			initial.map((block) => ({key: block.id === 0n ? crypto.randomUUID() : block.id.toString(), block})),
		);
		const [dragged, setDragged] = useState<string | null>(null);
		const [error, setError] = useState<string | null>(null);
		const [conflicted, setConflicted] = useState(false);
		const [saving, setSaving] = useState(false);

		// Адрес с домена клиента сервер не узнает — такой блок не сохраняется вовсе.
		const badEmbed = draft.some(
			(item) => item.block.kind.case === 'embed' && !checkEmbed(item.block.kind.value.url).ok,
		);
		const count = (kind: Block['kind']['case']) => draft.filter((item) => item.block.kind.case === kind).length;

		const change = (key: string, block: Block) =>
			setDraft(draft.map((item) => (item.key === key ? {key, block} : item)));

		const drop = (event: DragEvent, target: string) => {
			event.preventDefault();
			if (dragged === null || dragged === target) return;
			const from = draft.findIndex((item) => item.key === dragged);
			const to = draft.findIndex((item) => item.key === target);
			const next = [...draft];
			const [moved] = next.splice(from, 1);
			next.splice(to, 0, moved);
			setDraft(next);
			setDragged(null);
		};

		const submit = async () => {
			setSaving(true);
			setError(null);
			try {
				await save(draft.map((item) => item.block));
				onClose();
			} catch (cause) {
				if (cause instanceof ConnectError && cause.code === Code.Aborted) {
					setConflicted(true);
				} else {
					const detail = kitsulanError(cause);
					const violations = detail?.fieldViolations.map((v) => v.description).join('; ');
					setError(violations || detail?.message || String(cause));
				}
			} finally {
				setSaving(false);
			}
		};

		return (
			<div className={styles.editor}>
				{header}

				{draft.map((item) => (
					<section
						key={item.key}
						className={styles.block}
						onDragOver={(event) => event.preventDefault()}
						onDrop={(event) => drop(event, item.key)}
					>
						<div className={styles.blockBar}>
							<span
								className={styles.handle}
								draggable
								title={i18n._(DRAG)}
								onDragStart={() => setDragged(item.key)}
								onDragEnd={() => setDragged(null)}
							>
								⠿
							</span>
							<select
								className={styles.select}
								value={item.block.width}
								onChange={(event) => change(item.key, {...item.block, width: Number(event.target.value)})}
							>
								<option value={BlockWidth.FULL}>{i18n._(FULL)}</option>
								<option value={BlockWidth.HALF}>{i18n._(HALF)}</option>
							</select>
							{audience && (
								<select
									className={styles.select}
									value={item.block.audience}
									onChange={(event) => change(item.key, {...item.block, audience: Number(event.target.value)})}
								>
									<option value={Audience.EVERYONE}>{i18n._(TO_EVERYONE)}</option>
									<option value={Audience.NEWCOMERS}>{i18n._(TO_NEWCOMERS)}</option>
								</select>
							)}
							<button
								type="button"
								className={styles.remove}
								aria-label={i18n._(DELETE)}
								onClick={() => setDraft(draft.filter((other) => other.key !== item.key))}
							>
								×
							</button>
						</div>
						{kindEditor?.(item.block, (block) => change(item.key, block)) ?? (
							<CommonKindEditor block={item.block} onChange={(block) => change(item.key, block)} />
						)}
					</section>
				))}

				<div className={styles.adds}>
					{adds.map((add) => {
						const kind = add.kind();
						if (add.max !== undefined && count(kind.case) >= add.max) return null;
						return (
							<button
								key={String(kind.case)}
								type="button"
								className={styles.addInline}
								onClick={() => setDraft([...draft, newBlock(add.kind())])}
							>
								{i18n._(add.label)}
							</button>
						);
					})}
				</div>

				{conflicted && (
					<div className={styles.error}>
						{i18n._(conflict)}{' '}
						<Button small variant="secondary" onClick={onClose}>
							{i18n._(reload)}
						</Button>
					</div>
				)}
				{error !== null && <div className={styles.error}>{error}</div>}

				<div className={styles.footer}>
					<Button small variant="secondary" onClick={onClose}>
						{i18n._(CANCEL)}
					</Button>
					<Button small submitting={saving} disabled={conflicted || badEmbed} onClick={submit}>
						{i18n._(SAVE)}
					</Button>
				</div>
			</div>
		);
	},
);
