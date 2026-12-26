// SPDX-License-Identifier: AGPL-3.0-or-later
// Главная инстанса (Ш5.4а, Р110): справа на `/channels/@me` вместо пустоты. Часть инстанса — блоки
// администратора (текст, ссылки, карточки сообществ, встроенные страницы, приветствие новичкам);
// личная часть — «догнать» (Ш5.4в1, Р136), свои сообщества, «создать» и «вступить по коду» — есть
// всегда; администратору — напоминание о пустой визитке.

import {PrivacyNotice} from '@app/kitsulan/instance/PrivacyNotice';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {AddGuildModal, type AddGuildModalView} from '@app/features/guild/components/modals/AddGuildModal';
import GuildReadState from '@app/features/guild/state/GuildReadState';
import Guilds from '@app/features/guild/state/Guilds';
import {selectGuild} from '@app/features/navigation/commands/NavigationCommands';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {Scroller} from '@app/features/ui/components/Scroller';
import {getGuildIconURL} from '@app/features/user/utils/AvatarUtils';
import Window from '@app/features/window/state/Window';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import styles from '@app/kitsulan/home/InstanceHome.module.css';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {Directory} from './Directory';
import {mailText} from '@app/kitsulan/auth/Email';
import {HomeCatchUp} from '@app/kitsulan/home/HomeCatchUp';
import {HomeEditor} from '@app/kitsulan/home/HomeEditor';
import HomeStore from '@app/kitsulan/home/HomeStore';
import {initials} from '@app/kitsulan/home/initials';
import {PageGrid} from '@app/kitsulan/page/PageGrid';
import {hex} from '@app/kitsulan/rest/Convert';
import FrameVisibility from '@app/kitsulan/shell/FrameVisibility';
import {Audience, type Block, type CommunitiesBlock} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {ArrowClockwiseIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';
import {type ReactNode, useEffect, useState} from 'react';

const GOT_IT = msg({message: 'Got it'});
const EDIT_HOME = msg({message: 'Edit home', comment: 'Button of the instance admin on the instance home page.'});
const OPEN = msg({message: 'Open'});
const REFRESH = msg({
	message: 'Refresh',
	comment:
		'Button on the instance home page (KitsuLAN) in data saver mode: reloads the cards of pinned communities (members online, etc.).',
});
const JOIN = msg({message: 'Join'});
const HOME_JOIN_UNAVAILABLE = msg({
	message: 'Joining from home is unavailable',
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

/** Значок сообщества (Р282); нет или нет билета на картинки — буквы имени. */
const CommunityIcon = observer(
	({className, guildId, icon, name}: {className: string; guildId: string; icon: string | null; name: string}) => {
		const url = icon ? getGuildIconURL({id: guildId, icon}) : '';
		return (
			<span className={className} style={url ? {backgroundImage: `url("${url}")`} : undefined}>
				{url ? null : initials(name)}
			</span>
		);
	},
);

const CommunityCards = observer(({communities}: {communities: CommunitiesBlock}) => {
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
						<CommunityIcon
							className={styles.cardIcon}
							guildId={id}
							icon={guild && guild.iconBlake3.length > 0 ? hex(guild.iconBlake3) : null}
							name={name}
						/>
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
							<span className={styles.cardClosed}>{i18n._(HOME_JOIN_UNAVAILABLE)}</span>
						)}
					</div>
				);
			})}
		</div>
	);
});

/** Вид главной: закреплённые сообщества (Р114); прочие — общие виды сетки. */
function homeKind(block: Block): ReactNode | undefined {
	return block.kind.case === 'communities' ? <CommunityCards communities={block.kind.value} /> : undefined;
}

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
							<CommunityIcon className={styles.mineIcon} guildId={guild.id} icon={guild.icon} name={guild.name} />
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
	const [directory, setDirectory] = useState(false);
	const blocks = HomeStore.visibleBlocks;
	const lastNewcomer = blocks.findLastIndex((block) => block.audience === Audience.NEWCOMERS);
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

	// Живые карточки — пока главная на экране, раз в `refreshAfterMs`. Окно скрыто (другой аккаунт в
	// оболочке, свёрнуто, вкладка в фоне) — не опрашивать (Р367); снова на экране — сразу свежие.
	// Экономия трафика (Р367) — без опроса: один раз, если карточек ещё нет, дальше — «Обновить».
	const onScreen = FrameVisibility.visible && Window.onScreen;
	const saving = PassiveMode.on;
	const [refreshing, setRefreshing] = useState(false);
	const refreshNow = () => {
		setRefreshing(true);
		HomeStore.refreshLive()
			.catch(() => {})
			.finally(() => setRefreshing(false));
	};
	useEffect(() => {
		if (pinned === '' || !onScreen) return;
		if (saving) {
			if (HomeStore.cards.size === 0) HomeStore.refreshLive().catch(() => {});
			return;
		}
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
	}, [pinned, onScreen, saving]);

	if (directory)
		return (
			<Scroller className={styles.scroller} key="kitsulan-directory">
				<div className={styles.home}>
					<header className={styles.header}>
						<h1 className={styles.title}>{mailText('Каталог сообществ', 'Community directory')}</h1>
						<Button small variant="secondary" onClick={() => setDirectory(false)}>
							{mailText('На главную', 'Back home')}
						</Button>
					</header>
					<Directory admin={HomeStore.isAdmin} />
				</div>
			</Scroller>
		);

	return (
		<Scroller className={styles.scroller} key="kitsulan-instance-home">
			<div className={styles.home}>
				<header className={styles.header}>
					<h1 className={styles.title}>{RuntimeConfig.productName}</h1>
					<div className={styles.headerActions}>
						{KitsulanCapabilities.communityDirectory && !editing && (
							<Button small onClick={() => setDirectory(true)}>
								{mailText('Каталог сообществ', 'Community directory')}
							</Button>
						)}
						{saving && pinned !== '' && !editing && (
							<Button
								small
								variant="secondary"
								leftIcon={<ArrowClockwiseIcon size={14} weight="bold" />}
								submitting={refreshing}
								onClick={refreshNow}
								data-flx="kitsulan.home.refresh"
							>
								{i18n._(REFRESH)}
							</Button>
						)}
						{HomeStore.isAdmin && !editing && (
							<Button small variant="secondary" onClick={() => setEditing(true)}>
								{i18n._(EDIT_HOME)}
							</Button>
						)}
					</div>
				</header>
				<PrivacyNotice base={RuntimeConfig.apiEndpoint} />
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
					<PageGrid
						blocks={blocks}
						renderKind={homeKind}
						decorate={(block, index) => {
							if (block.audience !== Audience.NEWCOMERS) return {};
							return {
								className: styles.newcomers,
								before: <div className={styles.label}>{i18n._(FOR_NEWCOMERS)}</div>,
								after:
									index === lastNewcomer ? (
										<div className={styles.gotIt}>
											<Button small onClick={HomeStore.dismissWelcome}>
												{i18n._(GOT_IT)}
											</Button>
										</div>
									) : undefined,
							};
						}}
					/>
				)}
				{!editing && <HomeCatchUp />}
				{!editing && <MyCommunities />}
			</div>
		</Scroller>
	);
});
