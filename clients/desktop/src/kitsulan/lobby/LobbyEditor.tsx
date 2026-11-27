// SPDX-License-Identifier: AGPL-3.0-or-later
// Правка лобби на месте (Ш5.4в2, Р169–Р172): общий редактор страницы (`page/PageEditor`) с видами
// лобби — живые каналы и участники; аудитории нет — лобби видят все (Р172). Ненастроенное лобби
// правится, начиная с собранного по умолчанию. Сохраняется целиком против версии, с которой
// началась правка; правит `manage_guild`.

import {homeApi} from '@app/kitsulan/home/HomeStore';
import {defaultLobby} from '@app/kitsulan/lobby/DefaultLobby';
import LobbyStore from '@app/kitsulan/lobby/LobbyStore';
import {ADD_EMBED, ADD_LINKS, ADD_TEXT, type BlockAdd, PageEditor} from '@app/kitsulan/page/PageEditor';
import styles from '@app/kitsulan/page/PageEditor.module.css';
import {create} from '@bufbuild/protobuf';
import {
	type Block,
	EmbedBlockSchema,
	LinkSchema,
	LinksBlockSchema,
	LiveChannelsBlockSchema,
	MembersBlockSchema,
	PageSchema,
	TextBlockSchema,
} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {type ReactNode, useState} from 'react';

const ADD_LIVE = msg({
	message: '+ Live channels',
	comment: 'Adds a block with the most recently active channels to a community lobby.',
});
const ADD_MEMBERS = msg({
	message: '+ Members',
	comment: 'Adds a block with the number of members and members online to a community lobby.',
});
const LIVE_LIMIT = msg({
	message: 'How many channels',
	comment: 'Number of channels in the live channels block of a community lobby.',
});
const LIVE_HINT = msg({
	message: 'Text channels with the latest messages, the freshest first. Everyone sees only the channels they can open.',
	comment: 'Hint of the live channels block in the community lobby editor.',
});
const MEMBERS_HINT = msg({
	message: 'Total number of members and how many are online.',
	comment: 'Hint of the members block in the community lobby editor.',
});
const CONFLICT = msg({
	message: 'Someone has already changed the lobby. Reload it and edit again.',
	comment: 'Error when saving a community lobby built on an outdated version.',
});
const RELOAD = msg({message: 'Reload the lobby', comment: 'Discards the draft and opens the current community lobby.'});

/** Виды лобби и пределы контракта (`page.v1`): 3 встроенные страницы. */
const ADDS: ReadonlyArray<BlockAdd> = [
	{label: ADD_TEXT, kind: () => ({case: 'text', value: create(TextBlockSchema, {})})},
	{label: ADD_LINKS, kind: () => ({case: 'links', value: create(LinksBlockSchema, {links: [create(LinkSchema, {})]})})},
	{label: ADD_EMBED, kind: () => ({case: 'embed', value: create(EmbedBlockSchema, {})}), max: 3},
	{label: ADD_LIVE, kind: () => ({case: 'liveChannels', value: create(LiveChannelsBlockSchema, {limit: 5})}), max: 1},
	{label: ADD_MEMBERS, kind: () => ({case: 'members', value: create(MembersBlockSchema)}), max: 1},
];

const LiveChannelsEditor = ({block, onChange}: {block: Block; onChange: (block: Block) => void}) => {
	const {i18n} = useLingui();
	if (block.kind.case !== 'liveChannels') return null;
	return (
		<div className={styles.links}>
			<label className={styles.times}>
				{i18n._(LIVE_LIMIT)}
				<input
					className={styles.input}
					type="number"
					min={1}
					max={10}
					value={block.kind.value.limit || 5}
					onChange={(event) =>
						onChange({
							...block,
							kind: {
								case: 'liveChannels',
								value: create(LiveChannelsBlockSchema, {limit: Math.min(10, Math.max(1, Number(event.target.value) || 5))}),
							},
						})
					}
				/>
			</label>
			<p className={styles.hint}>{i18n._(LIVE_HINT)}</p>
		</div>
	);
};

const MembersHint = () => {
	const {i18n} = useLingui();
	return <p className={styles.hint}>{i18n._(MEMBERS_HINT)}</p>;
};

function lobbyKindEditor(block: Block, onChange: (block: Block) => void): ReactNode | undefined {
	switch (block.kind.case) {
		case 'liveChannels':
			return <LiveChannelsEditor block={block} onChange={onChange} />;
		case 'members':
			return <MembersHint />;
		default:
			return undefined;
	}
}

export const LobbyEditor = observer(({guildId, onClose}: {guildId: string; onClose: () => void}) => {
	const [base] = useState(() => {
		const lobby = LobbyStore.get(guildId);
		const blocks =
			lobby !== undefined && lobby.page.blocks.length > 0
				? lobby.page.blocks
				: // Собранное по умолчанию — как новые блоки: id выдаст сервер.
					defaultLobby(LobbyStore.description(guildId)).map((block) => ({...block, id: 0n}));
		return {version: lobby?.version ?? 0n, blocks};
	});

	const save = async (blocks: Array<Block>) => {
		const saved = await homeApi().guild.updateGuildLobby({
			guildId: BigInt(guildId),
			expectedVersion: base.version,
			page: create(PageSchema, {blocks}),
		});
		LobbyStore.put(guildId, saved.version, saved.page);
	};

	return (
		<PageEditor
			initial={base.blocks}
			adds={ADDS}
			audience={false}
			kindEditor={lobbyKindEditor}
			save={save}
			conflict={CONFLICT}
			reload={RELOAD}
			onClose={onClose}
		/>
	);
});
