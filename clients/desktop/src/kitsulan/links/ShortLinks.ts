// SPDX-License-Identifier: AGPL-3.0-or-later
// Короткие ссылки (Р337, Р340).
//
// - `/d/<код>` — код входа с другого устройства или ответа ключа через ядро: ядро ищет код и
//   переадресует туда, где его ждут (`KitsulanWeb.LinkController`).
// - `/s/<код>` — общая короткая ссылка (`LinkService`): на свой адрес инстанса (сообщение, канал,
//   приглашение) или на чужой сайт, если администратор их включил. Своя короткая ссылка в сообщении
//   рисуется как её цель (`useShortLinkTarget`): переход к сообщению, приглашение, а о чужом сайте
//   Fluxer предупреждает по настоящему адресу — иначе свой адрес обошёл бы его предупреждение
//   (`TrustedDomain` доверяет адресам инстанса). Пока цель не пришла, ссылка ведёт на страницу ядра,
//   а она о чужом сайте предупреждает сама.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {createKitsulanApi, type KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import type {ShortLink} from '@kitsulan/proto/kitsulan/link/v1/link_pb';
import {observable, runInAction} from 'mobx';
import {useEffect} from 'react';

/** Короткая ссылка на код: `https://chat.example` и `ABCDEFGHJKMN` → `https://chat.example/d/ABCDEFGHJKMN`. */
export function codeLink(instanceUrl: string, code: string): string {
	return `${new URL(instanceUrl).origin}/d/${encodeURIComponent(code)}`;
}

const CODE_LENGTH = 8;

/** Команды инстанса текущей учётной записи. */
export const linkApi = (): KitsulanApi => createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);

/** Адрес инстанса текущей учётной записи, без `/` в конце. */
function instanceOrigin(): string {
	return new URL(RuntimeConfig.webAppEndpoint).origin;
}

/** Адрес короткой ссылки на инстансе текущей учётной записи. */
export function shortLinkUrl(code: string): string {
	return `${instanceOrigin()}/s/${code}`;
}

/** Куда ведёт ссылка: свой путь — полным адресом инстанса, чужой сайт — как есть. */
export function shortLinkTarget(link: ShortLink, origin: string = instanceOrigin()): string {
	return link.target.case === 'path' ? `${origin}${link.target.value}` : (link.target.value ?? '');
}

/** Создать короткую ссылку; ответ — её адрес. */
export async function createShortLink(target: ShortLink['target']): Promise<string> {
	if (target.case === undefined) throw new Error('short link: no target');
	const reply = await linkApi().link.createShortLink({target});
	if (reply.link === undefined) throw new Error('short link: empty reply');
	return shortLinkUrl(reply.link.code);
}

// --- Разворачивание своих ссылок в сообщениях ---

type Resolution =
	| {readonly state: 'pending'}
	| {readonly state: 'gone'}
	| {readonly state: 'done'; readonly target: string};

const resolutions = observable.map<string, Resolution>();

/** Своя короткая ссылка: ключ кеша и код; чужая или не короткая — null. */
function ownShortLink(url: string): {key: string; code: string; origin: string} | null {
	const snapshot = RuntimeConfig.getSnapshotOrNull();
	if (snapshot === null || !url.includes('/s/')) return null;
	let parsed: URL;
	let origin: string;
	try {
		parsed = new URL(url);
		origin = new URL(snapshot.webAppEndpoint).origin;
	} catch {
		return null;
	}
	if (parsed.origin !== origin) return null;
	const match = /^\/s\/([A-Za-z0-9-]+)\/?$/u.exec(parsed.pathname);
	const code = match?.[1]?.replace(/-/gu, '').toUpperCase();
	if (code === undefined || code.length !== CODE_LENGTH) return null;
	return {key: `${snapshot.apiEndpoint}|${code}`, code, origin};
}

function resolve(key: string, code: string, origin: string): void {
	if (resolutions.has(key)) return;
	runInAction(() => resolutions.set(key, {state: 'pending'}));
	linkApi()
		.link.resolveShortLink({code})
		.then(
			(reply) => {
				const target = reply.link === undefined ? null : shortLinkTarget(reply.link, origin);
				runInAction(() => {
					if (target) resolutions.set(key, {state: 'done', target});
				});
			},
			(error: unknown) => {
				// Нет ссылки — так и остаётся (страница ядра скажет «Страницы нет»); сбой или предел —
				// попробуем снова позже.
				if (error instanceof ConnectError && error.code === Code.NotFound) {
					runInAction(() => resolutions.set(key, {state: 'gone'}));
					return;
				}
				setTimeout(() => runInAction(() => resolutions.delete(key)), 30_000);
			},
		);
}

/**
 * Адрес, которым рисовать ссылку: своя короткая — её цель, когда она пришла (`ResolveShortLink`, один
 * раз за запуск); остальные — как есть.
 */
export function useShortLinkTarget(url: string): string {
	useEffect(() => {
		const own = ownShortLink(url);
		if (own !== null) resolve(own.key, own.code, own.origin);
	}, [url]);
	const own = ownShortLink(url);
	if (own === null) return url;
	const resolution = resolutions.get(own.key);
	return resolution?.state === 'done' ? resolution.target : url;
}
