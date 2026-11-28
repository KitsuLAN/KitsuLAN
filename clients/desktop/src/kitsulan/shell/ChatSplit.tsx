// SPDX-License-Identifier: AGPL-3.0-or-later
// Чаты рядом в окне аккаунта (Ш5.4г, г3, Р183): ряд видов канала с ручкой между ними. Чат в фокусе —
// канал адреса окна, обычный вид Fluxer; соседний — тот же вид по своему каналу в режиме `side`. Щелчок
// в соседний чат переводит адрес на его канал без записи в историю — он становится чатом в фокусе;
// один канал — в одном чате. Пока оболочка не прислала новый ряд после перехода, чат в фокусе уже
// показывает новый адрес. Лента соседнего чата грузится здесь: Fluxer грузит только канал адреса.
// Участники — у чата в фокусе, когда ему хватает ширины (Р184): правило Fluxer меряет окно, а не чат.
// Канала соседнего чата больше нет (удалили канал, закрыли беседу) — окно просит оболочку убрать чат;
// судить можно только после готовности шлюза: до неё каналов нет совсем.

import {DMChannelView} from '@app/features/channel/components/channel_view/DMChannelView';
import {GuildChannelView} from '@app/features/channel/components/channel_view/GuildChannelView';
import Channels from '@app/features/channel/state/Channels';
import GatewaySessions from '@app/features/gateway/transport/GatewaySessionPool';
import {ChannelMessages} from '@app/features/messaging/state/ChannelMessages';
import Messages from '@app/features/messaging/state/MessagingMessages';
import * as RouterUtils from '@app/features/navigation/utils/RouterUtils';
import styles from '@app/kitsulan/shell/ChatSplit.module.css';
import FrameChats, {chatChannelId} from '@app/kitsulan/shell/FrameChats';
import {postToShell} from '@app/kitsulan/shell/FrameLink';
import {ME} from '@fluxer/constants/src/AppConstants';
import {observer} from 'mobx-react-lite';
import {type PointerEvent as ReactPointerEvent, useEffect, useLayoutEffect, useRef, useState} from 'react';

/** Самый узкий чат: уже его шапка и поле ввода теряют смысл. */
const MIN_CHAT_PX = 360;
/** Чат с участниками: лента не уже ~30rem и список участников (16.5rem). */
const MEMBERS_FIT_PX = 760;

/** Лента соседнего чата: Fluxer грузит сообщения только канала адреса — догрузить, если пусто. */
function ensureLoaded(channelId: string): void {
	const messages = ChannelMessages.get(channelId);
	if (messages !== undefined && (messages.length > 0 || messages.ready)) return;
	const channel = Channels.getChannel(channelId);
	if (channel === undefined) return;
	Messages.handleChannelSelect({guildId: channel.guildId ?? (channel.isPrivate() ? ME : undefined), channelId});
}

const ChatPane = observer(
	({
		channelId,
		focused,
		messageId,
		membersFit,
	}: {
		channelId: string;
		focused: boolean;
		messageId?: string;
		membersFit: boolean;
	}) => {
		const channel = Channels.getChannel(channelId);
		if (channel === undefined) return null;
		const pane = focused ? 'main' : 'side';
		if (channel.isPrivate()) {
			return (
				<DMChannelView
					channelId={channelId}
					pane={pane}
					membersFit={membersFit}
					data-flx="kitsulan.chat-split.dm-channel-view"
				/>
			);
		}
		return (
			<GuildChannelView
				channelId={channelId}
				guildId={channel.guildId}
				messageId={focused ? messageId : undefined}
				pane={pane}
				membersFit={membersFit}
				data-flx="kitsulan.chat-split.guild-channel-view"
			/>
		);
	},
);

interface ChatSplitProps {
	/** Канал адреса окна — чат в фокусе. */
	readonly routeChannelId: string;
	readonly messageId?: string;
}

export const ChatSplit = observer(({routeChannelId, messageId}: ChatSplitProps) => {
	const row = useRef<HTMLDivElement>(null);
	const lastFocused = useRef(0);
	const [dragWeights, setDragWeights] = useState<ReadonlyArray<number> | null>(null);
	const [widths, setWidths] = useState<ReadonlyArray<number>>([]);
	const ids = FrameChats.panes.map((pane) => chatChannelId(pane.path));
	// Адрес ушёл на канал, которого нет в ряду: чат в фокусе уже показывает его.
	let focusedIndex = ids.indexOf(routeChannelId);
	if (focusedIndex < 0) {
		focusedIndex = Math.min(lastFocused.current, ids.length - 1);
		ids[focusedIndex] = routeChannelId;
	}
	lastFocused.current = focusedIndex;
	const weights = dragWeights ?? FrameChats.panes.map((pane) => pane.weight);
	const sideKey = ids.filter((id, index) => id !== null && index !== focusedIndex).join(' ');

	useEffect(() => {
		for (const id of sideKey.split(' ')) if (id !== '') ensureLoaded(id);
	}, [sideKey]);

	// Канала соседнего чата нет, а шлюз готов — чат убирается.
	const gatewayReady = GatewaySessions.foregroundConnection.isReady;
	const goneSide = FrameChats.panes.find((pane, index) => {
		const id = chatChannelId(pane.path);
		return index !== focusedIndex && id !== null && Channels.getChannel(id) === undefined;
	});
	useEffect(() => {
		if (gatewayReady && goneSide !== undefined) postToShell({type: 'close-chat', path: goneSide.path});
	}, [gatewayReady, goneSide?.path]);

	// Ширины чатов — для участников.
	useLayoutEffect(() => {
		const root = row.current;
		if (root === null) return;
		const measure = () => {
			const next = [...root.querySelectorAll<HTMLElement>('[data-chat]')].map((chat) =>
				Math.round(chat.getBoundingClientRect().width),
			);
			setWidths((previous) => (previous.join(' ') === next.join(' ') ? previous : next));
		};
		measure();
		const observer = new ResizeObserver(measure);
		for (const chat of root.querySelectorAll('[data-chat]')) observer.observe(chat);
		return () => observer.disconnect();
	}, [ids.join(' ')]);

	const startResize = (index: number) => (event: ReactPointerEvent<HTMLDivElement>) => {
		const root = row.current;
		if (root === null) return;
		event.preventDefault();
		const widths = [...root.querySelectorAll<HTMLElement>('[data-chat]')].map((chat) => chat.getBoundingClientRect().width);
		const startX = event.clientX;
		const pair = widths[index] + widths[index + 1];
		let latest = widths;
		const move = (moveEvent: PointerEvent) => {
			const left = Math.min(pair - MIN_CHAT_PX, Math.max(MIN_CHAT_PX, widths[index] + moveEvent.clientX - startX));
			latest = [...widths];
			latest[index] = Math.round(left);
			latest[index + 1] = Math.round(pair - left);
			setDragWeights(latest);
		};
		const stop = () => {
			window.removeEventListener('pointermove', move);
			window.removeEventListener('pointerup', stop);
			postToShell({type: 'chat-weights', weights: latest});
			setDragWeights(null);
		};
		window.addEventListener('pointermove', move);
		window.addEventListener('pointerup', stop);
	};

	return (
		<div className={styles.row} ref={row}>
			{ids.map((channelId, index) => {
				const focused = index === focusedIndex;
				const path = FrameChats.panes[index]?.path;
				return [
					index > 0 && (
						<div
							key={`divider-${index}`}
							className={styles.divider}
							role="separator"
							aria-orientation="vertical"
							onPointerDown={startResize(index - 1)}
							onDoubleClick={() => postToShell({type: 'chat-weights', weights: ids.map(() => 1)})}
						/>
					),
					<section
						key={channelId ?? `chat-${index}`}
						data-chat
						className={`${styles.chat} ${focused ? styles.chatFocused : ''}`}
						style={{flex: `${weights[index] ?? 1} 1 0`}}
						// Щелчок в соседний чат — он в фокусе: адрес окна — его канал, без записи в историю.
						onPointerDownCapture={() => {
							if (focused || path === undefined || channelId === null) return;
							FrameChats.switchFocusTo(channelId);
							RouterUtils.replaceWith(path);
						}}
					>
						{channelId !== null && (
							<ChatPane
								channelId={channelId}
								focused={focused}
								messageId={focused ? messageId : undefined}
								membersFit={(widths[index] ?? 0) >= MEMBERS_FIT_PX}
							/>
						)}
					</section>,
				];
			})}
		</div>
	);
});
