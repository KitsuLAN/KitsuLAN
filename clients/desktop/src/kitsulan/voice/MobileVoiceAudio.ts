// SPDX-License-Identifier: AGPL-3.0-or-later
// Голос на телефоне (29.11, звонок с двух телефонов по локальной сети). Fluxer играет голоса через Web Audio
// (`webAudioMix` LiveKit): так работают громкость участника выше 100% и выбор устройства вывода. Но на
// Android звук Web Audio идёт каналом «медиа», а не «звонок»: собеседника слышно только с громкостью медиа,
// разговорный динамик не включается, и эхоподавление телефона не видит, что звучит. На телефоне голоса —
// обычным путём WebRTC браузера (`<audio>` от `RoomAudioRenderer`): Android играет их как звонок.
// Цена — громкость участника не выше 100% и вывод выбирает система. На iPhone на время голоса — сессия
// разговора (Audio Session API, Safari 16.4+).

import {Platform} from '@app/features/platform/types/Platform';

/** Голоса идут через Web Audio — везде, кроме телефона. */
export const voiceThroughWebAudio = (): boolean => !Platform.isMobileBrowser;

/** Громкость участника: без Web Audio её держит `<audio>`, а у него не больше 1. */
export const participantVolume = (volume: number): number => (voiceThroughWebAudio() ? volume : Math.min(volume, 1));

interface AudioSessionLike {
	type: string;
}

function audioSession(): AudioSessionLike | null {
	if (!Platform.isMobileBrowser) return null;
	return (navigator as Navigator & {audioSession?: AudioSessionLike}).audioSession ?? null;
}

/** Вошли в голос: на iPhone — сессия разговора, звук как у звонка. */
export function enterVoiceAudioSession(): void {
	const session = audioSession();
	if (session) session.type = 'play-and-record';
}

/** Вышли из голоса: сессию решает система. */
export function leaveVoiceAudioSession(): void {
	const session = audioSession();
	if (session) session.type = 'auto';
}
