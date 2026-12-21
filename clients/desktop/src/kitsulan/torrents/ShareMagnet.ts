// SPDX-License-Identifier: AGPL-3.0-or-later
import type {TrackedTorrent} from './TrackedTorrents';

// Строим заново. Исходный текст, имя, трекеры и веб-сиды могут содержать чужие пропуска.
export function shareMagnet({v1, v2}: Pick<TrackedTorrent, 'v1' | 'v2'>): string | null {
	const topics: Array<string> = [];
	if (v1 !== null && /^[a-f0-9]{40}$/i.test(v1)) topics.push(`xt=urn:btih:${v1}`);
	if (v2 !== null && /^[a-f0-9]{64}$/i.test(v2)) topics.push(`xt=urn:btmh:1220${v2}`);
	return topics.length ? `magnet:?${topics.join('&')}` : null;
}
