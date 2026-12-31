// SPDX-License-Identifier: AGPL-3.0-or-later
export type DownloadPolicy = {
	originKiB: number;
	lanKiB: number;
	cacheMiB: number;
	trim: boolean;
	scheduled: boolean;
	days: number;
	start: string;
	end: string;
};

export const defaults: DownloadPolicy = {
	originKiB: 0, lanKiB: 0, cacheMiB: 0, trim: false, scheduled: false,
	days: 127, start: '00:00', end: '08:00',
};

const time = (value: string) => typeof value === 'string' && /^([01]\d|2[0-3]):[0-5]\d$/.test(value);
export const policyKey = 'kitsulan.shell.download-policy.v1';

export function validPolicy(p: DownloadPolicy) {
	return !!p && [p.originKiB, p.lanKiB, p.cacheMiB].every((v) => Number.isSafeInteger(v) && v >= 0 && v <= 16777216) &&
		typeof p.trim === 'boolean' && typeof p.scheduled === 'boolean' &&
		Number.isInteger(p.days) && p.days > 0 && p.days <= 127 && time(p.start) && time(p.end) && p.start !== p.end;
}

// Local civil time. A window crossing midnight belongs to the day it starts on.
export function allowed(p: DownloadPolicy, date: Date) {
	if (!p.scheduled) return true;
	const now = String(date.getHours()).padStart(2, '0') + ':' + String(date.getMinutes()).padStart(2, '0');
	const day = (date.getDay() + 6) % 7;
	const today = !!(p.days & (1 << day));
	if (p.start < p.end) return today && p.start <= now && now < p.end;
	return (today && now >= p.start) || (now < p.end && !!(p.days & (1 << ((day + 6) % 7))));
}
