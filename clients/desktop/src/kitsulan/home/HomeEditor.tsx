// SPDX-License-Identifier: AGPL-3.0-or-later
// Правка главной на месте (Ш5.4а, Р113, Р116): администратор инстанса видит те же блоки, но с
// управлением — содержимое, ширина, кому показывать, порядок перетаскиванием; встроенные страницы
// (Ш5.4б) с проверкой адреса до сохранения; срочное объявление;
// закреп своих сообществ и вход с главной; строка визитки. Сохраняется страница целиком против
// версии, с которой началась правка: её изменили — «обновите и правьте заново».

import Guilds from '@app/features/guild/state/Guilds';
import {Button} from '@app/features/ui/button/Button';
import {checkEmbed} from '@app/kitsulan/home/HomeEmbed';
import HomeStore, {homeApi} from '@app/kitsulan/home/HomeStore';
import styles from '@app/kitsulan/home/HomeEditor.module.css';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {create} from '@bufbuild/protobuf';
import {Code, ConnectError} from '@connectrpc/connect';
import {
	CommunityRefSchema,
	HomeAudience,
	type HomeBlock,
	HomeBlockSchema,
	HomeBlockWidth,
	HomeCommunitiesSchema,
	HomeEmbedSchema,
	HomeLinkSchema,
	HomeLinksSchema,
	type HomeNotice,
	HomeNoticeSchema,
	HomePageSchema,
	HomeTextSchema,
} from '@kitsulan/proto/kitsulan/home/v1/home_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {type DragEvent, useEffect, useState} from 'react';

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
const ADD_TEXT = msg({message: '+ Text', comment: 'Adds a text block to the instance home page.'});
const ADD_LINKS = msg({message: '+ Links', comment: 'Adds a block of links to the instance home page.'});
const ADD_COMMUNITIES = msg({
	message: '+ Communities',
	comment: 'Adds a block of pinned communities to the instance home page.',
});
const ADD_EMBED = msg({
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
/** Пределы контракта (`home.v1.HomeEmbed`, `HomePage`). */
const MAX_EMBEDS = 5;
const EMBED_HEIGHTS = {min: 240, max: 1600, default: 720};
const ADD_LINK = msg({message: 'Add a link', comment: 'Adds one more link to a links block of the instance home page.'});
const LINK_TITLE = msg({message: 'Link title', comment: 'Placeholder of a link title on the instance home page.'});
const LINK_URL = msg({message: 'https://…', comment: 'Placeholder of a link address on the instance home page.'});
const PIN_HINT = msg({
	message: 'You can pin communities you are in.',
	comment: 'Hint above the list of communities an instance admin can pin on the home page.',
});
const JOIN_FROM_HOME = msg({
	message: 'Join from the home page',
	comment: 'Toggle of a pinned community: people can join it from the instance home page without an invite.',
});
const NOTICE = msg({message: 'Urgent notice', comment: 'Instance home page notice shown as a banner above the client.'});
const NOTICE_FROM = msg({message: 'Show from', comment: 'Start time of the urgent notice on the instance home page.'});
const NOTICE_UNTIL = msg({message: 'until', comment: 'End time of the urgent notice on the instance home page.'});
const ADD_NOTICE = msg({message: 'Add a notice', comment: 'Adds an urgent notice to the instance home page.'});
const DESCRIPTION = msg({
	message: 'Description for invitations',
	comment: 'One-line instance description shown before sign-in, on the add-server screen and invite links.',
});
const DESCRIPTION_HINT = msg({
	message: 'Visible before sign-in, up to 200 characters.',
	comment: 'Hint under the instance description field on the home page editor.',
});
const CONFLICT = msg({
	message: 'Someone has already changed the home page. Reload it and edit again.',
	comment: 'Error when saving the instance home page built on an outdated version.',
});
const RELOAD = msg({message: 'Reload the home page', comment: 'Discards the draft and opens the current home page.'});
const DRAG = msg({message: 'Drag to reorder', comment: 'Handle of an instance home page block.'});

interface Item {
	/** Ключ для React: id блока или временный — у нового блока id выдаст сервер. */
	readonly key: string;
	readonly block: HomeBlock;
}

function items(): Array<Item> {
	return HomeStore.page.blocks.map((block) => ({key: block.id.toString(), block}));
}

function newBlock(kind: HomeBlock['kind']): Item {
	return {
		key: crypto.randomUUID(),
		block: create(HomeBlockSchema, {
			width: HomeBlockWidth.FULL,
			audience: HomeAudience.EVERYONE,
			kind,
		}),
	};
}

// `datetime-local` — местное время без зоны; 0 — без границы.
function toLocalInput(ms: bigint): string {
	if (ms <= 0n) return '';
	const date = new Date(Number(ms));
	return new Date(date.getTime() - date.getTimezoneOffset() * 60_000).toISOString().slice(0, 16);
}

function fromLocalInput(value: string): bigint {
	return value === '' ? 0n : BigInt(new Date(value).getTime());
}

const CommunitiesEditor = observer(
	({refs, onChange}: {refs: ReadonlyArray<bigint>; onChange: (refs: Array<bigint>) => void}) => {
		const {i18n} = useLingui();
		const [joinOverride, setJoinOverride] = useState(new Map<bigint, boolean>());
		const guilds = Guilds.getGuilds()
			.slice()
			.sort((a, b) => a.name.localeCompare(b.name));
		const joinFromHome = (id: bigint) =>
			joinOverride.get(id) ?? HomeStore.cards.get(id)?.preview?.guild?.joinFromHome ?? false;
		const setJoin = async (id: bigint, allowed: boolean) => {
			setJoinOverride(new Map(joinOverride).set(id, allowed));
			await homeApi().guild.updateGuild({guildId: id, joinFromHome: allowed});
			void HomeStore.refreshLive().catch(() => {});
		};
		return (
			<div className={styles.communities}>
				<p className={styles.hint}>{i18n._(PIN_HINT)}</p>
				{guilds.map((guild) => {
					const id = BigInt(guild.id);
					const pinned = refs.includes(id);
					return (
						<div key={guild.id} className={styles.community}>
							<label className={styles.check}>
								<input
									type="checkbox"
									checked={pinned}
									onChange={(event) =>
										onChange(event.target.checked ? [...refs, id] : refs.filter((ref) => ref !== id))
									}
								/>
								{guild.name}
							</label>
							{pinned && (
								<label className={styles.check}>
									<input
										type="checkbox"
										checked={joinFromHome(id)}
										onChange={(event) => void setJoin(id, event.target.checked)}
									/>
									{i18n._(JOIN_FROM_HOME)}
								</label>
							)}
						</div>
					);
				})}
			</div>
		);
	},
);

function BlockEditor({item, onChange}: {item: Item; onChange: (block: HomeBlock) => void}) {
	const {i18n} = useLingui();
	const {block} = item;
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
							kind: {case: 'text', value: create(HomeTextSchema, {markdown: event.target.value})},
						})
					}
				/>
			);
		case 'links': {
			const links = kind.value.links;
			const setLinks = (next: typeof links) =>
				onChange({...block, kind: {case: 'links', value: create(HomeLinksSchema, {links: next})}});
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
							onClick={() => setLinks([...links, create(HomeLinkSchema, {})])}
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
				onChange({...block, kind: {case: 'embed', value: create(HomeEmbedSchema, {...embed, ...patch})}});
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
		case 'communities':
			return (
				<CommunitiesEditor
					refs={kind.value.communities.map((ref) => ref.guildId)}
					onChange={(refs) =>
						onChange({
							...block,
							kind: {
								case: 'communities',
								value: create(HomeCommunitiesSchema, {
									communities: refs.map((guildId) => create(CommunityRefSchema, {guildId})),
								}),
							},
						})
					}
				/>
			);
		default:
			return null;
	}
}

function NoticeEditor({notice, onChange}: {notice: HomeNotice | undefined; onChange: (n: HomeNotice | undefined) => void}) {
	const {i18n} = useLingui();
	if (notice === undefined) {
		return (
			<button type="button" className={styles.addInline} onClick={() => onChange(create(HomeNoticeSchema, {}))}>
				{i18n._(ADD_NOTICE)}
			</button>
		);
	}
	// Новый текст — новое объявление: id 0, сервер выдаст свой, и закрытое прежнее покажется снова.
	const set = (patch: Partial<HomeNotice>) => onChange({...notice, ...patch});
	return (
		<div className={styles.notice}>
			<div className={styles.linkRow}>
				<input
					className={styles.input}
					value={notice.text}
					maxLength={300}
					onChange={(event) => set({text: event.target.value, id: 0n})}
				/>
				<button
					type="button"
					className={styles.remove}
					aria-label={i18n._(DELETE)}
					onClick={() => onChange(undefined)}
				>
					×
				</button>
			</div>
			<div className={styles.times}>
				{i18n._(NOTICE_FROM)}
				<input
					type="datetime-local"
					className={styles.input}
					value={toLocalInput(notice.startsAtMs)}
					onChange={(event) => set({startsAtMs: fromLocalInput(event.target.value)})}
				/>
				{i18n._(NOTICE_UNTIL)}
				<input
					type="datetime-local"
					className={styles.input}
					value={toLocalInput(notice.endsAtMs)}
					onChange={(event) => set({endsAtMs: fromLocalInput(event.target.value)})}
				/>
			</div>
		</div>
	);
}

export const HomeEditor = observer(({onClose}: {onClose: () => void}) => {
	const {i18n} = useLingui();
	const [baseVersion] = useState(HomeStore.version);
	const [draft, setDraft] = useState(items);
	const [notice, setNotice] = useState(HomeStore.page.notice);
	const [description, setDescription] = useState<string | null>(null);
	const [dragged, setDragged] = useState<string | null>(null);
	const [error, setError] = useState<string | null>(null);
	const [conflict, setConflict] = useState(false);
	const [saving, setSaving] = useState(false);

	useEffect(() => {
		homeApi()
			.instance.getInstanceInfo({})
			.then((info) => setDescription(info.instance?.description ?? ''))
			.catch(() => setDescription(''));
	}, []);

	const embeds = draft.filter((item) => item.block.kind.case === 'embed');
	// Адрес с домена клиента сервер не узнает — такой блок не сохраняется вовсе.
	const badEmbed = embeds.some((item) => item.block.kind.case === 'embed' && !checkEmbed(item.block.kind.value.url).ok);

	const change = (key: string, block: HomeBlock) =>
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

	const save = async () => {
		setSaving(true);
		setError(null);
		try {
			const page = create(HomePageSchema, {blocks: draft.map((item) => item.block), notice});
			await homeApi().home.updateInstanceHome({expectedVersion: baseVersion, page});
			if (description !== null) {
				await homeApi().instance.updateInstanceSettings({description});
				HomeStore.setDescription(description);
			}
			onClose();
		} catch (cause) {
			if (cause instanceof ConnectError && cause.code === Code.Aborted) {
				setConflict(true);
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
			<label className={styles.field}>
				<span className={styles.fieldLabel}>{i18n._(DESCRIPTION)}</span>
				<input
					className={styles.input}
					value={description ?? ''}
					maxLength={200}
					disabled={description === null}
					onChange={(event) => setDescription(event.target.value)}
				/>
				<span className={styles.hint}>{i18n._(DESCRIPTION_HINT)}</span>
			</label>

			<div className={styles.field}>
				<span className={styles.fieldLabel}>{i18n._(NOTICE)}</span>
				<NoticeEditor notice={notice} onChange={setNotice} />
			</div>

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
							<option value={HomeBlockWidth.FULL}>{i18n._(FULL)}</option>
							<option value={HomeBlockWidth.HALF}>{i18n._(HALF)}</option>
						</select>
						<select
							className={styles.select}
							value={item.block.audience}
							onChange={(event) => change(item.key, {...item.block, audience: Number(event.target.value)})}
						>
							<option value={HomeAudience.EVERYONE}>{i18n._(TO_EVERYONE)}</option>
							<option value={HomeAudience.NEWCOMERS}>{i18n._(TO_NEWCOMERS)}</option>
						</select>
						<button
							type="button"
							className={styles.remove}
							aria-label={i18n._(DELETE)}
							onClick={() => setDraft(draft.filter((other) => other.key !== item.key))}
						>
							×
						</button>
					</div>
					<BlockEditor item={item} onChange={(block) => change(item.key, block)} />
				</section>
			))}

			<div className={styles.adds}>
				<button
					type="button"
					className={styles.addInline}
					onClick={() => setDraft([...draft, newBlock({case: 'text', value: create(HomeTextSchema, {})})])}
				>
					{i18n._(ADD_TEXT)}
				</button>
				<button
					type="button"
					className={styles.addInline}
					onClick={() =>
						setDraft([
							...draft,
							newBlock({case: 'links', value: create(HomeLinksSchema, {links: [create(HomeLinkSchema, {})]})}),
						])
					}
				>
					{i18n._(ADD_LINKS)}
				</button>
				<button
					type="button"
					className={styles.addInline}
					onClick={() =>
						setDraft([...draft, newBlock({case: 'communities', value: create(HomeCommunitiesSchema, {})})])
					}
				>
					{i18n._(ADD_COMMUNITIES)}
				</button>
				{embeds.length < MAX_EMBEDS && (
					<button
						type="button"
						className={styles.addInline}
						onClick={() => setDraft([...draft, newBlock({case: 'embed', value: create(HomeEmbedSchema, {})})])}
					>
						{i18n._(ADD_EMBED)}
					</button>
				)}
			</div>

			{conflict && (
				<div className={styles.error}>
					{i18n._(CONFLICT)}{' '}
					<Button small variant="secondary" onClick={onClose}>
						{i18n._(RELOAD)}
					</Button>
				</div>
			)}
			{error !== null && <div className={styles.error}>{error}</div>}

			<div className={styles.footer}>
				<Button small variant="secondary" onClick={onClose}>
					{i18n._(CANCEL)}
				</Button>
				<Button small submitting={saving} disabled={conflict || badEmbed} onClick={save}>
					{i18n._(SAVE)}
				</Button>
			</div>
		</div>
	);
});
