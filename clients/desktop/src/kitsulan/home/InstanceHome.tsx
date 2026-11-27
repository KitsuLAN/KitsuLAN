// SPDX-License-Identifier: AGPL-3.0-or-later
// Главная инстанса (Ш5.4а, Р110): справа на `/channels/@me` вместо пустоты. Часть инстанса — блоки
// администратора (текст, ссылки, карточки сообществ, встроенные страницы, приветствие новичкам);
// личная часть — «догнать» (Ш5.4в1, Р136), свои сообщества, «создать» и «вступить по коду» — есть
// всегда; администратору — напоминание о пустой визитке.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {AddGuildModal, type AddGuildModalView} from '@app/features/guild/components/modals/AddGuildModal';
import GuildReadState from '@app/features/guild/state/GuildReadState';
import Guilds from '@app/features/guild/state/Guilds';
import {openExternalUrlWithWarning} from '@app/features/messaging/utils/ExternalLinkUtils';
import {SafeMarkdown} from '@app/features/messaging/components/markdown';
import {selectGuild} from '@app/features/navigation/commands/NavigationCommands';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {Scroller} from '@app/features/ui/components/Scroller';
import styles from '@app/kitsulan/home/InstanceHome.module.css';
import {HomeCatchUp} from '@app/kitsulan/home/HomeCatchUp';
import {HomeEditor} from '@app/kitsulan/home/HomeEditor';
import {HomeEmbedBlock} from '@app/kitsulan/home/HomeEmbed';
import HomeStore from '@app/kitsulan/home/HomeStore';
import {initials} from '@app/kitsulan/home/initials';
import {
	HomeAudience,
	type HomeBlock,
	HomeBlockWidth,
	type HomeCommunities,
	type HomeLinks,
} from '@kitsulan/proto/kitsulan/home/v1/home_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useEffect, useState} from 'react';

const GOT_IT = msg({message: 'Got it'});
const EDIT_HOME = msg({message: 'Edit home', comment: 'Button of the instance admin on the instance home page.'});
const OPEN = msg({message: 'Open'});
const JOIN = msg({message: 'Join'});
const INVITE_ONLY = msg({
	message: 'Invite only',
	comment: 'Card of a community pinned on the instance home page that does not allow joining from there.',
});
const FOR_NEWCOMERS = msg({
	message: 'For newcomers',
	comment: 'Label of an instance home page block shown only to people who have not dismissed the welcome yet.',
});
const YOUR_COMMUNITIES = msg({
	message: 'Your communities',
	comment: 'Heading of the personal part of the instance home page: communities the person is in.',
});
const CREATE = msg({message: 'Create a community'});
const JOIN_BY_CODE = msg({message: 'Join a community'});
const MEMBERS = msg({message: '{count, plural, one {# member} other {# members}}'});
const EMPTY_DESCRIPTION = msg({
	message: 'The instance description is empty: people see it before they sign in.',
	comment: 'Reminder to the instance admin on the instance home page.',
});
const FILL_IN = msg({
	message: 'Fill in',
	comment: 'Opens the instance home page editor where the instance description is set.',
});
const ONLINE = msg({
	message: '{count} online',
	comment: 'Number of community members online on a card of the instance home page.',
});

function openAddGuild(view: AddGuildModalView): void {
	ModalCommands.push(modal(() => <AddGuildModal initialView={view} />));
}

const Links = ({links}: {links: HomeLinks}) => (
	<ul className={styles.links}>
		{links.links.map((link) => (
			<li key={`${link.title}:${link.url}`}>
				<button type="button" className={styles.link} onClick={() => openExternalUrlWithWarning(link.url)}>
					{link.title}
				</button>
			</li>
		))}
	</ul>
);

const CommunityCards = observer(({communities}: {communities: HomeCommunities}) => {
	const {i18n} = useLingui();
	const [joining, setJoining] = useState<bigint | null>(null);
	return (
		<div className={styles.cards}>
			{communities.communities.map((ref) => {
				const card = HomeStore.cards.get(ref.guildId);
				if (card === undefined) return null;
				const guild = card.preview?.guild;
				const name = guild?.name ?? '';
				const id = ref.guildId.toString();
				const join = async () => {
					setJoining(ref.guildId);
					try {
						await HomeStore.join(ref.guildId);
					} finally {
						setJoining(null);
					}
				};
				return (
					<div key={id} className={styles.card}>
						<div className={styles.cardIcon}>{initials(name)}</div>
						<div className={styles.cardBody}>
							<div className={styles.cardName}>{name}</div>
							{guild?.description ? <div className={styles.cardDescription}>{guild.description}</div> : null}
							<div className={styles.cardCounts}>
								{i18n._(MEMBERS, {count: card.preview?.memberCount ?? 0})} ·{' '}
								{i18n._(ONLINE, {count: card.preview?.onlineCount ?? 0})}
							</div>
						</div>
						{card.member ? (
							<Button small variant="secondary" onClick={() => selectGuild(id)}>
								{i18n._(OPEN)}
							</Button>
						) : card.joinable ? (
							<Button small submitting={joining === ref.guildId} onClick={join}>
								{i18n._(JOIN)}
							</Button>
						) : (
							<span className={styles.cardClosed}>{i18n._(INVITE_ONLY)}</span>
						)}
					</div>
				);
			})}
		</div>
	);
});

const Block = observer(({block, last}: {block: HomeBlock; last: boolean}) => {
	const {i18n} = useLingui();
	const newcomers = block.audience === HomeAudience.NEWCOMERS;
	const kind = block.kind;
	return (
		<section
			className={[
				styles.block,
				block.width === HomeBlockWidth.HALF ? styles.half : styles.full,
				newcomers ? styles.newcomers : '',
			].join(' ')}
		>
			{newcomers && <div className={styles.label}>{i18n._(FOR_NEWCOMERS)}</div>}
			{kind.case === 'text' && (
				<div className={styles.text}>
					<SafeMarkdown content={kind.value.markdown} />
				</div>
			)}
			{kind.case === 'links' && <Links links={kind.value} />}
			{kind.case === 'communities' && <CommunityCards communities={kind.value} />}
			{kind.case === 'embed' && <HomeEmbedBlock blockId={block.id} embed={kind.value} />}
			{newcomers && last && (
				<div className={styles.gotIt}>
					<Button small onClick={HomeStore.dismissWelcome}>
						{i18n._(GOT_IT)}
					</Button>
				</div>
			)}
		</section>
	);
});

const MyCommunities = observer(() => {
	const {i18n} = useLingui();
	const guilds = Guilds.getGuilds()
		.slice()
		.sort((a, b) => a.name.localeCompare(b.name));
	return (
		<section className={styles.personal}>
			<h2 className={styles.heading}>{i18n._(YOUR_COMMUNITIES)}</h2>
			{guilds.length > 0 && (
				<div className={styles.mine}>
					{guilds.map((guild) => (
						<button key={guild.id} type="button" className={styles.mineItem} onClick={() => selectGuild(guild.id)}>
							<span className={styles.mineIcon}>{initials(guild.name)}</span>
							<span className={styles.mineName}>{guild.name}</span>
							{GuildReadState.guildIsUnread(guild.id) && <span className={styles.unread} />}
						</button>
					))}
				</div>
			)}
			<div className={styles.actions}>
				<Button small onClick={() => openAddGuild('create_guild')}>
					{i18n._(CREATE)}
				</Button>
				<Button small variant="secondary" onClick={() => openAddGuild('join_guild')}>
					{i18n._(JOIN_BY_CODE)}
				</Button>
			</div>
		</section>
	);
});

export const InstanceHome = observer(() => {
	const {i18n} = useLingui();
	const [editing, setEditing] = useState(false);
	const blocks = HomeStore.visibleBlocks;
	const lastNewcomer = blocks.findLastIndex((block) => block.audience === HomeAudience.NEWCOMERS);
	const pinned = blocks
		.flatMap((block) => (block.kind.case === 'communities' ? block.kind.value.communities : []))
		.map((ref) => ref.guildId.toString())
		.join(',');

	// Открыта — значит, видел всё до текущей версии (Р115).
	useEffect(() => HomeStore.markSeen(), [HomeStore.version]);

	// Визитку администратору — для напоминания о пустой (Р136).
	useEffect(() => {
		if (HomeStore.isAdmin) HomeStore.loadDescription();
	}, [HomeStore.isAdmin]);

	// Живые карточки — пока главная на экране, раз в `refreshAfterMs`.
	useEffect(() => {
		if (pinned === '') return;
		let timer = 0;
		let active = true;
		const tick = () => {
			HomeStore.refreshLive()
				.catch(() => {})
				.finally(() => {
					if (active) timer = window.setTimeout(tick, HomeStore.refreshAfterMs);
				});
		};
		tick();
		return () => {
			active = false;
			window.clearTimeout(timer);
		};
	}, [pinned]);

	return (
		<Scroller className={styles.scroller} key="kitsulan-instance-home">
			<div className={styles.home}>
				<header className={styles.header}>
					<h1 className={styles.title}>{RuntimeConfig.productName}</h1>
					{HomeStore.isAdmin && !editing && (
						<Button small variant="secondary" onClick={() => setEditing(true)}>
							{i18n._(EDIT_HOME)}
						</Button>
					)}
				</header>
				{HomeStore.isAdmin && !editing && HomeStore.description === '' && (
					<div className={styles.reminder}>
						<span>{i18n._(EMPTY_DESCRIPTION)}</span>
						<Button small variant="secondary" onClick={() => setEditing(true)}>
							{i18n._(FILL_IN)}
						</Button>
					</div>
				)}
				{editing && <HomeEditor onClose={() => setEditing(false)} />}
				{!editing && blocks.length > 0 && (
					<div className={styles.grid}>
						{blocks.map((block, index) => (
							<Block key={block.id.toString()} block={block} last={index === lastNewcomer} />
						))}
					</div>
				)}
				{!editing && <HomeCatchUp />}
				{!editing && <MyCommunities />}
			</div>
		</Scroller>
	);
});
