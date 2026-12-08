// SPDX-License-Identifier: AGPL-3.0-or-later
// Чужие камеры при экономии трафика (Р367, шаг 6): плитка с камерой ни на что не подписывается, пока
// человек не нажмёт «Показать камеру»; открытое помнится до конца звонка (ключ — голосовое подключение
// и участник). Режим включили посреди звонка — камеры, на которые плитки уже подписаны, остаются открытыми.
//
// Открытая камера просит слой по размеру плитки (`setVideoDimensions`): плитка Fluxer качество не задаёт,
// и LiveKit шлёт верхний слой даже маленькой плитке. Встроенный `adaptiveStream` LiveKit — не выход:
// подпиской Fluxer управляет сам. Режим выключили — снова верхний слой, как у Fluxer.

import {observeResize} from '@app/features/platform/utils/SharedResizeObserver';
import MediaEngine from '@app/features/voice/engine/MediaEngineFacade';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import styles from '@app/kitsulan/traffic/CameraGate.module.css';
import mediaStyles from '@app/kitsulan/traffic/MediaGate.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {VideoCameraIcon} from '@phosphor-icons/react';
import {type RemoteTrackPublication, Track, VideoQuality} from 'livekit-client';
import {observable, reaction, runInAction} from 'mobx';
import {observer} from 'mobx-react-lite';
import type React from 'react';
import {type RefObject, useEffect} from 'react';

const SHOW_CAMERA = msg({
	message: 'Show camera',
	comment: 'Data saver (KitsuLAN): button on the tile of a call participant whose camera is on; starts receiving it.',
});

/** Открытые камеры: `подключение:участник`, только текущего звонка. */
const revealed = observable.set<string>();
let revealedCall = '';

function reveal(callId: string, identity: string): void {
	runInAction(() => {
		if (callId !== revealedCall) {
			revealed.clear();
			revealedCall = callId;
		}
		revealed.add(`${callId}:${identity}`);
	});
}

/**
 * Держать ли подписку на камеру участника: режим действует, идёт звонок и камеру ещё не открывали.
 * Читает наблюдаемое — вызывать при отрисовке наблюдателя (`observer`).
 */
export function cameraHeld(callId: string, identity: string): boolean {
	if (!PassiveMode.on || callId === '') return false;
	return !revealed.has(`${callId}:${identity}`);
}

// Режим включили посреди звонка: камеры, на которые уже подписаны, — открытые. Реакция успевает до
// перерисовки плиток, поэтому они не отписываются и не подписываются снова.
reaction(
	() => PassiveMode.on,
	(on) => {
		const room = MediaEngine.room;
		const callId = MediaEngine.connectionId;
		if (!on || room === null || callId === null) return;
		for (const participant of room.remoteParticipants.values()) {
			if (participant.getTrackPublication(Track.Source.Camera)?.isSubscribed) reveal(callId, participant.identity);
		}
	},
);

function stop(event: React.SyntheticEvent): void {
	event.preventDefault();
	event.stopPropagation();
}

interface CameraGateOverlayProps {
	readonly callId: string;
	readonly identity: string;
	/** У участника включена камера. */
	readonly available: boolean;
}

/** «Показать камеру» поверх плитки, пока подписку держит режим. */
export const CameraGateOverlay = observer(({callId, identity, available}: CameraGateOverlayProps) => {
	const {i18n} = useLingui();
	if (!available || !cameraHeld(callId, identity)) return null;
	return (
		<div className={styles.overlay} data-flx="kitsulan.traffic.camera-gate">
			<button
				type="button"
				className={mediaStyles.button}
				onClick={(event) => {
					stop(event);
					reveal(callId, identity);
				}}
				onMouseDown={(event) => event.stopPropagation()}
				onKeyDown={(event) => {
					if (event.key === 'Enter' || event.key === ' ') event.stopPropagation();
				}}
				data-flx="kitsulan.traffic.camera-gate.show"
			>
				<VideoCameraIcon size={14} weight="bold" aria-hidden={true} />
				{i18n._(SHOW_CAMERA)}
			</button>
		</div>
	);
});

const DEBOUNCE_MS = 250;
/** Меньше 15 % — тот же слой: не дёргать сервер на каждый пиксель. */
const DEAD_BAND = 0.15;

/**
 * Слой открытой камеры, пока действует режим: сразу после подписки — нижний (без указаний LiveKit
 * просит верхний), с приходом дорожки — по размеру плитки. Выключили режим — верхний слой, как у Fluxer.
 * `enabled` — режим действует, камера чужая и открыта; `hasTrack` — дорожка пришла.
 */
export function useCameraDemand(
	enabled: boolean,
	publication: RemoteTrackPublication | undefined,
	element: RefObject<HTMLElement | null>,
	hasTrack: boolean,
): void {
	useEffect(() => {
		const target = element.current;
		if (!enabled || publication === undefined || typeof publication.setVideoDimensions !== 'function' || !target) {
			return;
		}
		let changed = false;
		// Без указаний — верхний слой; `setVideoDimensions` действует только с пришедшей дорожкой.
		const restore = () => {
			if (changed && !PassiveMode.on && publication.isDesired) publication.setVideoQuality(VideoQuality.HIGH);
		};
		if (!hasTrack) {
			if (publication.isDesired) {
				publication.setVideoQuality(VideoQuality.LOW);
				changed = true;
			}
			return restore;
		}
		let applied: {width: number; height: number} | null = null;
		let timer: ReturnType<typeof setTimeout> | null = null;
		const apply = () => {
			timer = null;
			const rect = target.getBoundingClientRect();
			const ratio = target.ownerDocument.defaultView?.devicePixelRatio ?? 1;
			const width = Math.round(rect.width * ratio);
			const height = Math.round(rect.height * ratio);
			if (width <= 0 || height <= 0) return;
			if (
				applied !== null &&
				Math.abs(width - applied.width) <= applied.width * DEAD_BAND &&
				Math.abs(height - applied.height) <= applied.height * DEAD_BAND
			) {
				return;
			}
			applied = {width, height};
			changed = true;
			publication.setVideoDimensions(applied);
		};
		const schedule = () => {
			if (timer === null) timer = setTimeout(apply, DEBOUNCE_MS);
		};
		apply();
		const stopObserving = typeof ResizeObserver === 'undefined' ? null : observeResize(target, schedule);
		return () => {
			if (timer !== null) clearTimeout(timer);
			stopObserving?.();
			restore();
		};
	}, [enabled, publication, element, hasTrack]);
}
