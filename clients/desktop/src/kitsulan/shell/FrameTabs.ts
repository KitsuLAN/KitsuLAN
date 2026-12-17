// SPDX-License-Identifier: AGPL-3.0-or-later
// Вкладки оболочки со стороны окна (Ш5.4г, Р180): окно знает каналы, сообщества и собеседников,
// поэтому подписи вкладок и их счётчики делает оно — для адресов, которые прислала оболочка. Отсюда же
// — новая вкладка (Ctrl+щелчок, средняя кнопка, пункт меню), «Открыть рядом», «В отдельное окно» и
// пересылка Alt+1…9: фокус почти всегда в окне, а вкладки — у оболочки. На телефоне вкладок нет (Р182) — и новая вкладка не открывается.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import Channels from '@app/features/channel/state/Channels';
import {getDMDisplayName} from '@app/features/channel/utils/ChannelUtils';
import Guilds from '@app/features/guild/state/Guilds';
import ReadStates from '@app/features/read_state/state/ReadStates';
import MobileLayout from '@app/features/ui/state/MobileLayout';
import Users from '@app/features/user/state/Users';
import {getGuildIconURL, getUserAvatarURL} from '@app/features/user/utils/AvatarUtils';
import {isHomePath} from '@app/kitsulan/home/HomeRoutes';
import {inShellFrame, postToShell} from '@app/kitsulan/shell/FrameLink';
import {type TabInfo, tabDigit, tabSetStep} from '@app/kitsulan/shell/FrameProtocol';
import {ME} from '@fluxer/constants/src/AppConstants';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import {i18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {compareStructural, reaction} from 'mobx';

const HOME_DESCRIPTOR = msg({message: 'Home'});
const DIRECT_MESSAGES_DESCRIPTOR = msg({message: 'Direct messages'});
const FAVORITES_DESCRIPTOR = msg({message: 'Favorites'});
const LOBBY_DESCRIPTOR = msg({message: 'Lobby'});
const MEMBERS_DESCRIPTOR = msg({message: 'Members'});
const NOTIFICATIONS_DESCRIPTOR = msg({message: 'Notifications'});
const BOOKMARKS_DESCRIPTOR = msg({message: 'Bookmarks'});
const MENTIONS_DESCRIPTOR = msg({message: 'Mentions'});
const YOU_DESCRIPTOR = msg({message: 'You'});

const PAGE_TITLES: Readonly<Record<string, typeof HOME_DESCRIPTOR>> = {
	'/notifications': NOTIFICATIONS_DESCRIPTOR,
	'/bookmarks': BOOKMARKS_DESCRIPTOR,
	'/mentions': MENTIONS_DESCRIPTOR,
	'/you': YOU_DESCRIPTOR,
	[`/channels/${ME}`]: DIRECT_MESSAGES_DESCRIPTOR,
	'/channels/@favorites': FAVORITES_DESCRIPTOR,
};

function instanceName(): string {
	return RuntimeConfig.productName || new URL(RuntimeConfig.apiEndpoint).host;
}

function info(path: string, title: string, subtitle: string | null, iconUrl: string | null, channelId?: string): TabInfo {
	return {
		path,
		title,
		subtitle,
		iconUrl: iconUrl === '' ? null : iconUrl,
		mentions: channelId === undefined ? 0 : ReadStates.getVisibleMentionCount(channelId),
		unread: channelId === undefined ? false : ReadStates.hasVisibleUnread(channelId),
	};
}

/** Подпись и счётчики адреса. Неизвестный адрес — сам адрес, без счётчиков. */
export function describePath(path: string): TabInfo {
	// Адрес вкладки может нести запрос (`FrameReporter`): подпись — по пути.
	const pathname = path.split('?')[0];
	if (isHomePath(pathname)) return info(path, i18n._(HOME_DESCRIPTOR), instanceName(), null);
	const page = PAGE_TITLES[pathname];
	if (page !== undefined) return info(path, i18n._(page), instanceName(), null);
	const [, root, scope, second] = pathname.split('/');
	if (root !== 'channels' || scope === undefined) return info(path, path, instanceName(), null);
	const channelId = second === undefined || second === 'lobby' || second === 'members' ? undefined : second;
	const channel = channelId === undefined ? undefined : Channels.getChannel(channelId);
	if (scope === ME || scope === '@favorites') {
		if (channel === undefined) return info(path, path, instanceName(), null);
		if (channel.type === ChannelTypes.DM) {
			const recipient = Users.getUser(channel.recipientIds[0] ?? '');
			const avatar = recipient ? getUserAvatarURL({id: recipient.id, avatar: recipient.avatar}) : null;
			return info(path, getDMDisplayName(channel), i18n._(DIRECT_MESSAGES_DESCRIPTOR), avatar, channel.id);
		}
		return info(path, getDMDisplayName(channel), i18n._(DIRECT_MESSAGES_DESCRIPTOR), null, channel.id);
	}
	const guild = Guilds.getGuild(scope);
	const guildName = guild?.name ?? null;
	const guildIcon = guild ? getGuildIconURL({id: guild.id, icon: guild.icon}) : null;
	if (second === 'lobby') return info(path, i18n._(LOBBY_DESCRIPTOR), guildName, guildIcon);
	if (second === 'members') return info(path, i18n._(MEMBERS_DESCRIPTOR), guildName, guildIcon);
	if (channel === undefined) return info(path, guildName ?? path, instanceName(), guildIcon);
	const name = channel.name ?? path;
	const textLike = channel.type === ChannelTypes.GUILD_TEXT || channel.type === ChannelTypes.GUILD_ANNOUNCEMENT;
	return info(path, textLike ? `#${name}` : name, guildName, guildIcon, channel.id);
}

/** Пока оболочка следит за адресами — присылать их подписи при каждом изменении. */
export function watchTabPaths(paths: ReadonlyArray<string>): () => void {
	return reaction(
		() => paths.map(describePath),
		(tabs) => postToShell({type: 'tab-info', tabs}),
		{fireImmediately: true, equals: compareStructural},
	);
}

/** Вкладки есть: окно в оболочке и не телефон. */
export function tabsAvailable(): boolean {
	return inShellFrame() && !MobileLayout.enabled;
}

/** Ctrl/⌘+щелчок или средняя кнопка — открыть новой вкладкой, как в браузере. */
export function wantsNewTab(event: {readonly button?: number; readonly ctrlKey: boolean; readonly metaKey: boolean}): boolean {
	return tabsAvailable() && (event.button === 1 || event.ctrlKey || event.metaKey);
}

/** Открыть адрес этого окна новой вкладкой; средняя кнопка — в фоне. */
export function openInNewTab(path: string, activate = true): void {
	postToShell({type: 'open-tab', path, activate});
}

/** «Открыть рядом» из меню канала: чатом рядом в этом окне (Р184). */
export function openBeside(path: string): void {
	postToShell({type: 'open-beside', path});
}

/** «В отдельное окно» из меню канала (Р187): окно откроет это же окно, когда оболочка ответит. */
export function openInSeparateWindow(path: string): void {
	postToShell({type: 'open-popout', path});
}

/** Адрес канала: сообщества — `/channels/<сообщество>/<канал>`, личный — `/channels/@me/<канал>`. */
export function channelPath(guildId: string | null | undefined, channelId: string): string {
	return `/channels/${guildId ?? ME}/${channelId}`;
}

/** Пересылать оболочке Alt+1…9 и Ctrl+Alt+стрелки (наборы, Р194); возвращает остановку. */
export function forwardTabKeys(): () => void {
	if (!inShellFrame()) return () => {};
	const onKey = (event: KeyboardEvent) => {
		if (!tabsAvailable()) return;
		const digit = tabDigit(event);
		const step = digit === null ? tabSetStep(event) : null;
		if (digit === null && step === null) return;
		event.preventDefault();
		event.stopPropagation();
		postToShell(digit !== null ? {type: 'tab-key', digit} : {type: 'tab-set-key', step: step ?? 1});
	};
	window.addEventListener('keydown', onKey, true);
	return () => window.removeEventListener('keydown', onKey, true);
}
