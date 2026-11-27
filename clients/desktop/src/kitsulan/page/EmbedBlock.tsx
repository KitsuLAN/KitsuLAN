// SPDX-License-Identifier: AGPL-3.0-or-later
// Встроенная страница — блок главной и лобби (Ш5.4б, Р117, Р118, `docs/REVIEW_home_page.md` § 4.4): чужое веб-приложение
// в рамке. До щелчка — ни запроса, ни веса: карточка с доменом. Рамка — в песочнице без перехода всего
// окна, без камеры, микрофона, геолокации, буфера обмена и `Referer`; живёт, только пока главная на
// экране и окно аккаунта видно (Р64).

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {openExternalUrlWithWarning} from '@app/features/messaging/utils/ExternalLinkUtils';
import {Button} from '@app/features/ui/button/Button';
import EmbedConsent, {consentKey} from '@app/kitsulan/page/EmbedConsent';
import styles from '@app/kitsulan/page/EmbedBlock.module.css';
import FrameVisibility from '@app/kitsulan/shell/FrameVisibility';
import type {EmbedBlock} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';

/** Без `allow-top-navigation`: страница не уведёт клиент. `allow-same-origin` безопасен только для чужого origin. */
const SANDBOX = 'allow-scripts allow-same-origin allow-forms allow-popups allow-popups-to-escape-sandbox';
const DENIED = ['camera', 'microphone', 'geolocation', 'clipboard-read', 'clipboard-write', 'display-capture'];
const PERMISSIONS = DENIED.map((feature) => `${feature} 'none'`).join('; ');
/** Высота, если сервер её не проставил (`EmbedBlock.height`). */
const DEFAULT_HEIGHT = 720;

const THIRD_PARTY = msg({
	message: 'Third-party website',
	comment: 'Label above a page from another site embedded in the instance home page.',
});
const LOAD = msg({message: 'Load', comment: 'Loads a page from another site embedded in the instance home page.'});
const UNLOAD = msg({
	message: 'Unload',
	comment: 'Unloads an embedded page of the instance home page and asks again before loading it next time.',
});
const OPEN_IN_BROWSER = msg({message: 'Open in browser'});
const LOAD_HINT = msg({
	message: 'The page is loaded from {host}. That site will see your IP address.',
	comment: 'Shown before a person loads a page from another site embedded in the instance home page.',
});
const NOT_EMBEDDABLE = msg({
	message: 'This page cannot be embedded: it is not https or it comes from the client’s own domain.',
	comment: 'Shown instead of an embedded page of the instance home page that breaks the embedding rules.',
});

export type EmbedCheck = {readonly ok: true; readonly url: URL} | {readonly ok: false; readonly reason: 'address' | 'own-domain'};

function hostOf(url: string): string | null {
	try {
		return new URL(url).hostname;
	} catch {
		return null;
	}
}

/**
 * Можно ли встроить: `https:`, без имени и пароля в адресе, домен — не клиента и не инстанса (их
 * хранилище и токены рамка с тем же origin достала бы из песочницы). Сервер проверяет домен инстанса,
 * клиент — ещё и свой: клиент может жить не на домене инстанса.
 */
export function checkEmbed(url: string): EmbedCheck {
	let parsed: URL;
	try {
		parsed = new URL(url);
	} catch {
		return {ok: false, reason: 'address'};
	}
	if (parsed.protocol !== 'https:' || parsed.username !== '' || parsed.password !== '') {
		return {ok: false, reason: 'address'};
	}
	const own = [location.hostname, hostOf(RuntimeConfig.apiEndpoint)];
	return own.includes(parsed.hostname) ? {ok: false, reason: 'own-domain'} : {ok: true, url: parsed};
}

export const EmbedBlockView = observer(({blockId, embed}: {blockId: bigint; embed: EmbedBlock}) => {
	const {i18n} = useLingui();
	const check = checkEmbed(embed.url);
	if (!check.ok) return <div className={styles.refused}>{i18n._(NOT_EMBEDDABLE)}</div>;

	const host = check.url.hostname;
	const key = consentKey(RuntimeConfig.apiEndpoint, blockId, host);
	const title = embed.title || host;
	const open = (
		<Button small variant="secondary" onClick={() => openExternalUrlWithWarning(check.url.href)}>
			{i18n._(OPEN_IN_BROWSER)}
		</Button>
	);

	if (!EmbedConsent.has(key)) {
		return (
			<div className={styles.ask}>
				<div className={styles.label}>{i18n._(THIRD_PARTY)}</div>
				<div className={styles.title}>{title}</div>
				<div className={styles.host}>{host}</div>
				<p className={styles.hint}>{i18n._(LOAD_HINT, {host})}</p>
				<div className={styles.actions}>
					<Button small onClick={() => EmbedConsent.allow(key)}>
						{i18n._(LOAD)}
					</Button>
					{open}
				</div>
			</div>
		);
	}

	return (
		<div className={styles.embed}>
			<div className={styles.bar}>
				<span className={styles.label}>{i18n._(THIRD_PARTY)}</span>
				<span className={styles.barTitle}>{embed.title ? `${embed.title} · ${host}` : host}</span>
				<span className={styles.barActions}>
					{open}
					<Button small variant="secondary" onClick={() => EmbedConsent.forget(key)}>
						{i18n._(UNLOAD)}
					</Button>
				</span>
			</div>
			{/* Скрытое окно аккаунта рамку не держит: вернулось — страница загрузится заново. */}
			{FrameVisibility.visible && (
				<iframe
					className={styles.frame}
					style={{height: embed.height || DEFAULT_HEIGHT}}
					src={check.url.href}
					title={title}
					sandbox={SANDBOX}
					allow={PERMISSIONS}
					referrerPolicy="no-referrer"
				/>
			)}
		</div>
	);
});
