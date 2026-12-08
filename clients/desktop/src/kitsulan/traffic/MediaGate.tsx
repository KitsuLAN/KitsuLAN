// SPDX-License-Identifier: AGPL-3.0-or-later
// Медиа при экономии трафика (Р367, шаг 5): картинки, видео, GIF и превью ссылок не грузятся, пока
// человек не нажмёт «Загрузить»; на их месте — размытый thumbhash из самого сообщения (без запроса) и
// размер, если он известен. Превью текстовых вложений — по «Показать». Загруженное помнится до конца
// сессии и при прокрутке не прячется. Швы Fluxer держат загрузку там же, где держат взрослый контент
// (`shouldLoadMedia`), — по `mediaHeld(адрес)`; ключ — адрес без запроса: продлённый пропуск
// (`AttachmentUrlRefresher`) и размер копии меняют только запрос.

import {formatFileSize} from '@app/features/messaging/utils/FileUtils';
import {getFormattingLocale} from '@app/features/user/utils/LocaleUtils';
import PassiveMode from '@app/kitsulan/gateway/PassiveMode';
import styles from '@app/kitsulan/traffic/MediaGate.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {DownloadSimpleIcon, EyeIcon} from '@phosphor-icons/react';
import {clsx} from 'clsx';
import {observable, reaction, runInAction} from 'mobx';
import {observer} from 'mobx-react-lite';
import type React from 'react';
import {createContext, useContext, useEffect, useState} from 'react';

const LOAD = msg({
	message: 'Load',
	comment: 'Data saver (KitsuLAN): button on a placeholder of an image, video or GIF that loads it.',
});
const LOAD_SIZE = msg({
	message: 'Load · {size}',
	comment:
		'Data saver (KitsuLAN): button on a placeholder of an image, video or GIF that loads it, with the file size, e.g. "Load · 1.2 MB". Preserve {size}; it is inserted by code.',
});
const SHOW_PREVIEW = msg({
	message: 'Show preview',
	comment: 'Data saver (KitsuLAN): button on a text file attachment that loads and shows its preview.',
});

/** Действует ли экономия трафика — для хуков вне наблюдателей (`observer`). */
export function useDataSaverOn(): boolean {
	const [on, setOn] = useState(() => PassiveMode.on);
	useEffect(() => reaction(() => PassiveMode.on, setOn, {fireImmediately: true}), []);
	return on;
}

/** Ключи загруженного по нажатию. */
const loaded = observable.set<string>();

function keyOf(url: string): string | null {
	if (!/^https?:/i.test(url)) return null;
	try {
		const parsed = new URL(url);
		return `${parsed.origin}${parsed.pathname}`;
	} catch {
		return null;
	}
}

/**
 * Держать ли загрузку: режим действует, адрес — сетевой и его ещё не загружали по нажатию. Читает
 * наблюдаемое — вызывать при отрисовке наблюдателя (`observer`).
 */
export function mediaHeld(url: string | null | undefined): boolean {
	if (!PassiveMode.on || url == null) return false;
	const key = keyOf(url);
	return key !== null && !loaded.has(key);
}

function load(url: string): void {
	const key = keyOf(url);
	if (key !== null) runInAction(() => loaded.add(key));
}

/** Размер файла для заглушки, когда её рисует компонент, не знающий вложения (одно медиа в сообщении). */
export const MediaGateSize = createContext<number | null>(null);

function stop(event: React.SyntheticEvent): void {
	event.preventDefault();
	event.stopPropagation();
}

interface MediaGateOverlayProps {
	readonly src: string | null | undefined;
	/** Размер файла; нет — из `MediaGateSize`. */
	readonly size?: number | null;
	/** В углу — когда в середине своя кнопка (воспроизведение видео). */
	readonly corner?: boolean;
}

/** Заглушка поверх медиа, пока его загрузку держит режим. */
export const MediaGateOverlay = observer(({src, size, corner = false}: MediaGateOverlayProps) => {
	const {i18n} = useLingui();
	const contextSize = useContext(MediaGateSize);
	if (src == null || !mediaHeld(src)) return null;
	const bytes = size ?? contextSize;
	const label =
		bytes != null && bytes > 0
			? i18n._(LOAD_SIZE, {size: formatFileSize(getFormattingLocale(), bytes)})
			: i18n._(LOAD);
	return (
		<div className={clsx(styles.overlay, corner && styles.corner)} data-flx="kitsulan.traffic.media-gate">
			<button
				type="button"
				className={styles.button}
				onClick={(event) => {
					stop(event);
					load(src);
				}}
				onMouseDown={(event) => event.stopPropagation()}
				onKeyDown={(event) => {
					if (event.key === 'Enter' || event.key === ' ') event.stopPropagation();
				}}
				data-flx="kitsulan.traffic.media-gate.load"
			>
				<DownloadSimpleIcon size={14} weight="bold" aria-hidden={true} />
				{label}
			</button>
		</div>
	);
});

interface ShowPreviewButtonProps {
	readonly url: string | null | undefined;
	readonly className: string;
	readonly iconSize: number | string;
}

/** «Показать» у текстового вложения, пока превью держит режим. */
export const ShowPreviewButton = observer(({url, className, iconSize}: ShowPreviewButtonProps) => {
	const {i18n} = useLingui();
	if (url == null || !mediaHeld(url)) return null;
	return (
		<button
			type="button"
			className={className}
			aria-label={i18n._(SHOW_PREVIEW)}
			onClick={(event) => {
				stop(event);
				load(url);
			}}
			data-flx="kitsulan.traffic.show-preview"
		>
			<EyeIcon size={iconSize} weight="bold" />
		</button>
	);
});
