// SPDX-License-Identifier: AGPL-3.0-or-later
import type {Channel} from '@app/features/channel/models/Channel';
import Permission from '@app/features/permissions/state/Permission';
import {http} from '@app/features/platform/transport/RestTransport';
import Users from '@app/features/user/state/Users';
import StageChannels from '@app/features/voice/state/StageChannels';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';
import {BroadcastAction as Action, type BroadcastResponse} from '@kitsulan/proto/kitsulan/voice/v1/voice_pb';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {createContext, type ReactNode, useContext, useEffect, useRef, useState} from 'react';
import styles from './Broadcast.module.css';

type Tab = 'chat' | 'permanent' | 'people';
type Input = {text?: string; target?: string; message?: string};

function useRoom(channel: Channel) {
	const {i18n} = useLingui();
	const ru = i18n.locale.startsWith('ru');
	const event = StageChannels.getInstance(channel.id)?.id ?? '0';
	const [room, setRoom] = useState<BroadcastResponse>();
	const [tab, select] = useState<Tab>('chat');
	const [error, setError] = useState('');
	const [busy, setBusy] = useState(false);
	const pending = useRef(false);
	const seq = useRef(0);
	const revision = useRef('0');

	// Only the mounted call holds these lines. No message store, draft cache or gateway snapshot.
	async function send(action: Action, fields: Input = {}) {
		const read = action === Action.VIEW;
		if (pending.current) return false;
		if (!read) {
			pending.current = true;
			setBusy(true);
			setError('');
		}
		const request = ++seq.current;
		try {
			const {body} = await http.post<BroadcastResponse>('/channels/' + channel.id + '/broadcast', {
				body: {action, event, revision: revision.current, ...fields},
			});
			if (request !== seq.current || body.broadcastId.toString() !== event) return false;
			revision.current = body.revision.toString();
			setRoom((prev) => {
				if (!prev || !body.joinedChat) return body;
				if (body.unchanged) return {...body, lines: prev.lines};
				if (!body.appendFromId) return body;
				return {...body, lines: [...prev.lines.filter((l) => l.id >= body.appendFromId), ...body.lines]};
			});
			return true;
		} catch {
			if (request !== seq.current) return false;
			if (read) {
				revision.current = '0';
				setRoom(undefined);
			} else {
				setError(
					ru
						? 'Действие недоступно. Проверьте права и интервал отправки.'
						: 'Action unavailable. Check permissions and slow mode.',
				);
			}
			return false;
		} finally {
			if (!read) {
				pending.current = false;
				setBusy(false);
			}
		}
	}

	useEffect(() => {
		if (event === '0') return;
		let stopped = false;
		let timer: ReturnType<typeof setTimeout>;
		const poll = async () => {
			await send(Action.VIEW);
			if (!stopped) timer = setTimeout(poll, 1500);
		};
		void poll();
		return () => {
			stopped = true;
			seq.current++;
			clearTimeout(timer);
		};
	}, [channel.id, event]);
	const host = room?.hostId.toString() === Users.currentUser?.id;
	const manage = host || !!room?.moderator;
	return {
		channel,
		event,
		ru,
		room,
		send,
		busy,
		error,
		host,
		manage,
		tab: tab === 'people' && !manage ? 'chat' : tab,
		select,
	};
}

const Context = createContext<ReturnType<typeof useRoom> | null>(null);
export const BroadcastProvider = observer(({channel, children}: {channel: Channel; children: ReactNode}) => {
	const value = useRoom(channel);
	return <Context.Provider value={value}>{children}</Context.Provider>;
});

export const BroadcastBar = observer(({openChat}: {openChat: () => void}) => {
	const {channel, ru, room, send, busy, error, manage, select} = useContext(Context)!;
	const [topic, setTopic] = useState('');
	const [ending, setEnding] = useState(false);
	const live = StageChannels.getInstance(channel.id);
	const canStart = Permission.can(Permissions.HOST_BROADCAST, channel);
	const remaining = Math.ceil((Number(room?.returnByMs ?? 0n) - Date.now()) / 1000);
	return (
		<section className={styles.bar} data-flx="broadcast.bar">
			{live ? (
				<>
					<strong className={styles.live}>{ru ? 'ЭФИР' : 'LIVE'}</strong>
					<b className={styles.topic}>{live.topic}</b>
					<span>
						{StageChannels.getCounts(channel.id).listenerCount} {ru ? 'в зале' : 'watching'}
					</span>
					{remaining > 0 && (
						<span>
							{ru ? 'Ждём ведущего' : 'Waiting for host'} {Math.floor(remaining / 60)}:
							{String(remaining % 60).padStart(2, '0')}
						</span>
					)}
					<button
						onClick={() => {
							select('chat');
							openChat();
						}}
					>
						{ru ? 'Чат эфира' : 'Stream chat'}
					</button>
					{manage && (
						<button
							onClick={() => {
								select('people');
								openChat();
							}}
						>
							{ru ? 'Зрители' : 'Viewers'}
						</button>
					)}
					{manage && (
						<button
							className={styles.danger}
							disabled={busy}
							onClick={() => (ending ? void send(Action.END) : setEnding(true))}
						>
							{ending ? (ru ? 'Завершить и удалить чат' : 'End and delete chat') : ru ? 'Завершить эфир' : 'End stream'}
						</button>
					)}
					{ending && <button onClick={() => setEnding(false)}>{ru ? 'Отмена' : 'Cancel'}</button>}
				</>
			) : canStart ? (
				<form
					className={styles.row}
					onSubmit={(e) => {
						e.preventDefault();
						void send(Action.START, {text: topic.trim()});
					}}
				>
					<input
						placeholder={ru ? 'Тема стрима' : 'Stream topic'}
						aria-label={ru ? 'Тема стрима' : 'Stream topic'}
						maxLength={120}
						value={topic}
						onChange={(e) => setTopic(e.target.value)}
					/>
					<button className={styles.primary} disabled={busy || !topic.trim()}>
						{ru ? 'Начать эфир' : 'Start stream'}
					</button>
				</form>
			) : (
				<span>{ru ? 'Ожидание начала стрима' : 'Waiting for the stream to start'}</span>
			)}
			{error && <span role="alert">{error}</span>}
		</section>
	);
});

export function BroadcastChat({permanent}: {permanent: ReactNode}) {
	const {ru, room, tab, select, manage, event} = useContext(Context)!;
	if (event === '0') return permanent;
	if (!room)
		return <div className={styles.notice}>{ru ? 'Подключение к чату эфира…' : 'Connecting to live chat…'}</div>;
	return (
		<div className={styles.chat}>
			<nav className={styles.tabs}>
				<button aria-pressed={tab === 'chat'} onClick={() => select('chat')}>
					{ru ? 'Эфир' : 'Live chat'}
				</button>
				<button aria-pressed={tab === 'permanent'} onClick={() => select('permanent')}>
					{ru ? 'Постоянный чат' : 'Permanent chat'}
				</button>
				{manage && (
					<button aria-pressed={tab === 'people'} onClick={() => select('people')}>
						{ru ? 'Зрители' : 'Viewers'}
					</button>
				)}
			</nav>
			{tab === 'permanent' ? permanent : tab === 'people' ? <Viewers /> : <TemporaryChat />}
		</div>
	);
}

function Viewers() {
	const {ru, room, send, busy, host} = useContext(Context)!;
	const [exclude, setExclude] = useState('');
	return (
		<div className={styles.scroll}>
			{!room?.viewers.length && <p>{ru ? 'Других зрителей пока нет' : 'No other viewers yet'}</p>}
			{room?.viewers.map((viewer) => {
				const target = viewer.userId.toString();
				return (
					<div key={target} className={styles.viewer}>
						<strong>{viewer.name}</strong>
						{viewer.moderator && <span>{ru ? 'Модератор' : 'Moderator'}</span>}
						{host && (!viewer.moderator || viewer.appointed) && (
							<button
								disabled={busy}
								onClick={() => void send(viewer.appointed ? Action.DISMISS : Action.APPOINT, {target})}
							>
								{viewer.appointed
									? ru
										? 'Снять назначение'
										: 'Dismiss'
									: ru
										? 'Назначить до конца эфира'
										: 'Appoint for this stream'}
							</button>
						)}
						{room.moderator && !viewer.moderator && (
							<>
								<button
									className={styles.danger}
									disabled={busy}
									onClick={() => (exclude === target ? void send(Action.EXCLUDE, {target}) : setExclude(target))}
								>
									{exclude === target
										? ru
											? 'Исключить до конца эфира'
											: 'Exclude until stream ends'
										: ru
											? 'Исключить'
											: 'Exclude'}
								</button>
								{exclude === target && <button onClick={() => setExclude('')}>{ru ? 'Отмена' : 'Cancel'}</button>}
							</>
						)}
					</div>
				);
			})}
		</div>
	);
}

function TemporaryChat() {
	const {ru, room, send, busy, channel} = useContext(Context)!;
	const [text, setText] = useState('');
	const [keep, setKeep] = useState('');
	const bottom = useRef(true);
	const list = useRef<HTMLDivElement>(null);
	useEffect(() => {
		if (bottom.current && list.current) list.current.scrollTop = list.current.scrollHeight;
	}, [room?.revision, room?.joinedChat]);
	if (!room?.joinedChat)
		return (
			<div className={styles.notice}>
				<strong>{ru ? 'Временный чат' : 'Temporary chat'}</strong>
				<p>
					{ru
						? 'После эфира чат удалится. Модераторы могут сохранить отдельные сообщения с именем автора в постоянном чате этого канала. Их увидят все, кому доступна история канала.'
						: 'This chat disappears when the stream ends. Moderators may save individual messages with the author’s name to this channel’s permanent chat. Anyone with history access can read them.'}
				</p>
				<button className={styles.primary} disabled={busy} onClick={() => void send(Action.JOIN_CHAT)}>
					{ru ? 'Войти в чат эфира' : 'Enter live chat'}
				</button>
			</div>
		);
	return (
		<>
			<div
				className={styles.scroll}
				role="log"
				ref={list}
				data-flx="broadcast.compact-chat"
				onScroll={(e) => {
					const el = e.currentTarget;
					bottom.current = el.scrollHeight - el.scrollTop - el.clientHeight < 40;
				}}
			>
				{!room.lines.length && <p>{ru ? 'Здесь появятся сообщения эфира' : 'Live messages will appear here'}</p>}
				{room.lines.map((line) => {
					const id = line.id.toString();
					return (
						<div key={id} className={styles.line}>
							<time>{new Date(Number(line.sentMs)).toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'})}</time>
							<bdi>{line.author}</bdi> <span dir="auto">{line.text}</span>
							{line.saved ? (
								<small>{ru ? 'Сохранено' : 'Saved'}</small>
							) : (
								room.moderator && (
									<button disabled={busy} onClick={() => setKeep(id)}>
										{ru ? 'Сохранить' : 'Save'}
									</button>
								)
							)}
							{keep === id && !line.saved && room.moderator && (
								<div className={styles.viewer}>
									<span>
										{ru ? 'Сохранить с именем автора в постоянный чат' : 'Save with author to permanent chat'} #
										{channel.name}?
									</span>
									<button disabled={busy} onClick={() => void send(Action.KEEP, {message: id})}>
										{ru ? 'Подтвердить' : 'Confirm'}
									</button>
									<button onClick={() => setKeep('')}>{ru ? 'Отмена' : 'Cancel'}</button>
								</div>
							)}
						</div>
					);
				})}
			</div>
			<form
				className={styles.row}
				onSubmit={async (e) => {
					e.preventDefault();
					if (text.trim() && (await send(Action.POST, {text}))) {
						bottom.current = true;
						setText((value) => (value === text ? '' : value));
					}
				}}
			>
				<input
					aria-label={ru ? 'Чат эфира' : 'Live chat'}
					placeholder={ru ? 'Сообщение до конца эфира' : 'Message until stream ends'}
					value={text}
					autoComplete="off"
					maxLength={1000}
					onChange={(e) => setText(e.target.value)}
				/>
				<button disabled={busy || !text.trim()} className={styles.primary}>
					{ru ? 'Отправить' : 'Send'}
				</button>
			</form>
		</>
	);
}
