// SPDX-License-Identifier: AGPL-3.0-or-later
// Чат в отдельном окне (Ш5.4г, г4, Р185–Р188). Окно — механизм Fluxer `PopoutWindow`: тот же Fluxer
// этого окна аккаунта дорисовывает вид канала в документ окна браузера, стили и тема копируются туда,
// меню и модалки рисуются там же. Второй копии Fluxer нет. Какой чат — говорит оболочка
// (`FrameChats.popoutPath`): окно одно на всю оболочку, его держит окно аккаунта, чей это чат; новый чат
// того же аккаунта — то же окно с новым видом (Р186).
//
// Браузер даёт открыть окно лишь в первые секунды после щелчка — щелчок в оболочке или в меню канала
// их и даёт. Окно закрыли или канала больше нет — окно аккаунта сообщает оболочке, вкладка снова
// обычная; «Вернуть» или браузер не дал открыть окно — чат снова на экране. Окно аккаунта выгружается
// (перезагрузка оболочки) — отдельное окно закрывается с ним (Р188).

import Channels from '@app/features/channel/state/Channels';
import GatewaySessions from '@app/features/gateway/transport/GatewaySessionPool';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {PopoutWindow, type PopoutWindowCloseReason} from '@app/features/ui/popout_window/PopoutWindow';
import {useActivityRecorder} from '@app/features/voice/hooks/useActivityRecorder';
import {ChatView, ensureChatLoaded} from '@app/kitsulan/shell/ChatView';
import FrameChats, {chatChannelId} from '@app/kitsulan/shell/FrameChats';
import {frameBinding, postToShell} from '@app/kitsulan/shell/FrameLink';
import {describePath} from '@app/kitsulan/shell/FrameTabs';
import {i18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {observer} from 'mobx-react-lite';
import {useCallback, useEffect, useRef} from 'react';

const POPOUT_WIDTH = 560;
const POPOUT_HEIGHT = 720;

const BLOCKED_DESCRIPTOR = msg({
	message: 'The browser did not open a separate window. Allow pop-ups for this site.',
	comment: 'Toast when the browser blocks the window a chat was moved into. Keep it short.',
});

const ChatPopout = observer(function ChatPopout({path, slotId}: {path: string; slotId: string}) {
	const channelId = chatChannelId(path);
	const channel = channelId === null ? undefined : Channels.getChannel(channelId);
	const known = channel !== undefined;
	const gatewayReady = GatewaySessions.foregroundConnection.isReady;
	// Отчёты окна — о нынешнем чате: окно живёт дольше одного адреса (Р186).
	const pathRef = useRef(path);
	pathRef.current = path;

	useEffect(() => {
		if (channelId !== null && known) ensureChatLoaded(channelId);
	}, [channelId, known]);

	// Канала нет, а шлюз готов (до готовности каналов нет совсем) — окно закрывается.
	useEffect(() => {
		if (gatewayReady && !known) postToShell({type: 'popout-closed', path});
	}, [gatewayReady, known, path]);

	useEffect(() => {
		const close = () => FrameChats.closePopoutWindow();
		window.addEventListener('pagehide', close);
		return () => {
			window.removeEventListener('pagehide', close);
			FrameChats.attachPopoutWindow(null);
		};
	}, []);

	// Работа в отдельном окне — тоже присутствие: окно аккаунта её не видит и сочло бы человека
	// отошедшим. События — те же, что Fluxer слушает у своего окна.
	const recordActivity = useActivityRecorder();
	const handleOpened = useCallback(
		(child: Window) => {
			FrameChats.attachPopoutWindow(child);
			const activity = () => recordActivity();
			const immediate = () => recordActivity(true);
			child.addEventListener('focus', () => {
				FrameChats.setPopoutFocused(true);
				immediate();
			});
			child.addEventListener('blur', () => FrameChats.setPopoutFocused(false));
			child.addEventListener('mousedown', immediate);
			for (const type of ['keydown', 'input', 'pointermove', 'wheel']) {
				child.addEventListener(type, activity, {passive: true});
			}
		},
		[recordActivity],
	);

	// Браузер не дал открыть окно — чат возвращается на экран, как «Вернуть»: человек его не теряет.
	const handleClosed = useCallback((_generation: number, reason: PopoutWindowCloseReason) => {
		FrameChats.attachPopoutWindow(null);
		if (reason === 'blocked') {
			ToastCommands.error(i18n._(BLOCKED_DESCRIPTOR));
			postToShell({type: 'popout-restore', path: pathRef.current});
			return;
		}
		postToShell({type: 'popout-closed', path: pathRef.current});
	}, []);

	const handleRestore = useCallback(() => postToShell({type: 'popout-restore', path: pathRef.current}), []);

	const label = describePath(path);
	return (
		<PopoutWindow
			windowKey={`kitsulan-chat:${slotId}`}
			windowGeneration={1}
			title={[label.title, label.subtitle].filter(Boolean).join(' — ')}
			showTitlebarTitle
			width={POPOUT_WIDTH}
			height={POPOUT_HEIGHT}
			isAlwaysOnTop={false}
			onRestore={handleRestore}
			onClosed={handleClosed}
			onWindowOpened={handleOpened}
		>
			{channelId !== null && known && <ChatView channelId={channelId} pane="popout" membersFit={false} />}
		</PopoutWindow>
	);
});

/** Хост отдельного окна в окне аккаунта: чата в окне нет или окно не в оболочке — ничего. */
export const ChatPopoutHost = observer(function ChatPopoutHost() {
	const path = FrameChats.popoutPath;
	if (path === null || frameBinding === null) return null;
	return <ChatPopout path={path} slotId={frameBinding.slotId} />;
});
