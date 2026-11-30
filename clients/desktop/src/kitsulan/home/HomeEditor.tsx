// SPDX-License-Identifier: AGPL-3.0-or-later
// Правка главной на месте (Ш5.4а, Р113, Р116): общий редактор страницы (`page/PageEditor`) плюс то,
// что есть только у главной, — визитка инстанса, срочное объявление, закреп своих сообществ и вход с
// главной. Сохраняется страница целиком против версии, с которой началась правка.

import Guilds from '@app/features/guild/state/Guilds';
import HomeStore, {homeApi} from '@app/kitsulan/home/HomeStore';
import {
	BACKGROUND_KIND,
	draftBlake3,
	ICON_KIND,
	type ImageDraft,
	imageDraft,
	InstanceImages,
} from '@app/kitsulan/home/InstanceImages';
import {ADD_EMBED, ADD_LINKS, ADD_TEXT, type BlockAdd, PageEditor} from '@app/kitsulan/page/PageEditor';
import styles from '@app/kitsulan/page/PageEditor.module.css';
import {create} from '@bufbuild/protobuf';
import {
	type Block,
	CommunitiesBlockSchema,
	CommunityRefSchema,
	EmbedBlockSchema,
	LinkSchema,
	LinksBlockSchema,
	type Notice,
	NoticeSchema,
	PageSchema,
	TextBlockSchema,
} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {type ReactNode, useEffect, useState} from 'react';

const DELETE = msg({message: 'Delete'});
const ADD_COMMUNITIES = msg({
	message: '+ Communities',
	comment: 'Adds a block of pinned communities to the instance home page.',
});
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

/** Виды главной и пределы контракта (`page.v1`): 5 встроенных страниц. */
const ADDS: ReadonlyArray<BlockAdd> = [
	{label: ADD_TEXT, kind: () => ({case: 'text', value: create(TextBlockSchema, {})})},
	{label: ADD_LINKS, kind: () => ({case: 'links', value: create(LinksBlockSchema, {links: [create(LinkSchema, {})]})})},
	{label: ADD_COMMUNITIES, kind: () => ({case: 'communities', value: create(CommunitiesBlockSchema, {})})},
	{label: ADD_EMBED, kind: () => ({case: 'embed', value: create(EmbedBlockSchema, {})}), max: 5},
];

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

function NoticeEditor({notice, onChange}: {notice: Notice | undefined; onChange: (n: Notice | undefined) => void}) {
	const {i18n} = useLingui();
	if (notice === undefined) {
		return (
			<button type="button" className={styles.addInline} onClick={() => onChange(create(NoticeSchema, {}))}>
				{i18n._(ADD_NOTICE)}
			</button>
		);
	}
	// Новый текст — новое объявление: id 0, сервер выдаст свой, и закрытое прежнее покажется снова.
	const set = (patch: Partial<Notice>) => onChange({...notice, ...patch});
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

/** Закрепы — вид только главной; прочие правит общий редактор. */
function homeKindEditor(block: Block, onChange: (block: Block) => void): ReactNode | undefined {
	if (block.kind.case !== 'communities') return undefined;
	return (
		<CommunitiesEditor
			refs={block.kind.value.communities.map((ref) => ref.guildId)}
			onChange={(refs) =>
				onChange({
					...block,
					kind: {
						case: 'communities',
						value: create(CommunitiesBlockSchema, {
							communities: refs.map((guildId) => create(CommunityRefSchema, {guildId})),
						}),
					},
				})
			}
		/>
	);
}

export const HomeEditor = observer(({onClose}: {onClose: () => void}) => {
	const {i18n} = useLingui();
	const [baseVersion] = useState(HomeStore.version);
	const [notice, setNotice] = useState(HomeStore.page.notice);
	const [description, setDescription] = useState<string | null>(null);
	// Значок и фон экрана входа (Р291) — визитка рядом с описанием.
	const [icon, setIcon] = useState<ImageDraft>(imageDraft(undefined));
	const [background, setBackground] = useState<ImageDraft>(imageDraft(undefined));

	useEffect(() => {
		homeApi()
			.instance.getInstanceInfo({})
			.then((info) => {
				setDescription(info.instance?.description ?? '');
				setIcon(imageDraft(info.instance?.iconBlake3));
				setBackground(imageDraft(info.instance?.backgroundBlake3));
			})
			.catch(() => setDescription(''));
	}, []);

	const save = async (blocks: Array<Block>) => {
		const page = create(PageSchema, {blocks, notice});
		await homeApi().home.updateInstanceHome({expectedVersion: baseVersion, page});
		if (description !== null) {
			const api = homeApi();
			const iconBlake3 = await draftBlake3(api, icon, ICON_KIND);
			const backgroundBlake3 = await draftBlake3(api, background, BACKGROUND_KIND);
			await api.instance.updateInstanceSettings({description, iconBlake3, backgroundBlake3});
			HomeStore.setDescription(description);
		}
	};

	const header = (
		<>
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

			{description !== null && (
				<InstanceImages icon={icon} background={background} onIcon={setIcon} onBackground={setBackground} />
			)}

			<div className={styles.field}>
				<span className={styles.fieldLabel}>{i18n._(NOTICE)}</span>
				<NoticeEditor notice={notice} onChange={setNotice} />
			</div>
		</>
	);

	return (
		<PageEditor
			initial={HomeStore.page.blocks}
			adds={ADDS}
			audience
			header={header}
			kindEditor={homeKindEditor}
			save={save}
			conflict={CONFLICT}
			reload={RELOAD}
			onClose={onClose}
		/>
	);
});
