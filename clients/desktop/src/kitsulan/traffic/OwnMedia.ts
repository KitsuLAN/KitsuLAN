// SPDX-License-Identifier: AGPL-3.0-or-later
// Свой звук и своя камера в звонке при экономии трафика (Р367, шаг 6).
//
// Микрофон — не больше 24 кбит/с и без RED. Потолок действует сразу: подстройка битрейта
// (`AdaptiveAudioBitrate`) читает его каждую секунду. RED договаривается при публикации микрофона,
// поэтому он — со следующего входа в звонок. Opus на 24 кбит/с хватает для речи; RED почти
// удваивает поток. Стерео при таком потолке не нужно: правило Fluxer (стерео — от 64 кбит/с) тоже
// дало бы моно. Чужие голоса без RED — опция комнаты `subscriberAudioRed` при входе
// (`VoiceEngineV2AppConnectionHostAdapter`).
//
// DTX не включаем: на fresh (08.12) с ним микрофон не передавал и речь — около 5 пакетов в секунду
// при любом звуке, и с кадром 10 мс, и с 20 мс; без DTX та же речь шла на 11–13 кбит/с.
//
// Своя камера — не выше 640×360 при 20 кадрах (`VoiceSettings.getCameraResolution`). Если режим
// переключили при включённой камере, она перезапускается с новым разрешением, как после смены
// разрешения в настройках.

import VoiceRuntime from '@app/features/voice/engine/VoiceRuntime';
import VoiceSettings from '@app/features/voice/state/VoiceSettings';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import type {TrackPublishOptions} from 'livekit-client';
import {reaction} from 'mobx';

const MICROPHONE_MAX_BPS = 24_000;

/** Опции публикации микрофона с учётом режима: потолок 24 кбит/с, без RED, моно. */
export function passiveMicrophoneOptions(options: TrackPublishOptions | undefined): TrackPublishOptions | undefined {
	if (!PassiveMode.on) return options;
	const maxBitrate = Math.min(options?.audioPreset?.maxBitrate ?? MICROPHONE_MAX_BPS, MICROPHONE_MAX_BPS);
	return {
		...options,
		audioPreset: {priority: 'high', ...options?.audioPreset, maxBitrate},
		red: false,
		forceStereo: false,
	};
}

// Режим переключили при включённой камере: разрешение меняется сразу. При выбранном в настройках
// 640×360 менять нечего.
reaction(
	() => PassiveMode.on,
	() => {
		if (VoiceSettings.cameraResolution === 'low') return;
		if (!VoiceRuntime.room?.localParticipant?.isCameraEnabled) return;
		VoiceRuntime.engine?.refreshCameraCaptureFromSettings();
	},
);
