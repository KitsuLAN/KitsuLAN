// SPDX-License-Identifier: AGPL-3.0-or-later

import {customProfileBadgeKey} from '@fluxer/constants/src/BadgeConstants';
import type {InstanceBadge} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {ProfileBadgePreviewResponse, ProfileBadgeResponse} from '@fluxer/schema/src/domains/user/ProfileBadgeSchemas';
import {i18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';

const ADMIN_LABEL = msg`Instance administrator`;
export const ADMIN_ICON = 'data:image/svg+xml,' + encodeURIComponent(
	`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
		<path fill="#ff963f" d="M16 1 30 6v8c0 8-6 14-14 17C8 28 2 22 2 14V6Z"/>
		<path fill="#a33a21" d="M16 4 27 8v6c0 6-4 11-11 14C9 25 5 20 5 14V8Z"/>
		<path fill="#fff3d4" d="m8 8 6 5h4l6-5-1 8 1 2-8 6-8-6 1-2Z"/>
		<path fill="#75241a" d="m10 16 4 1-1 2Zm12 0-4 1 1 2Zm-8 4h4l-2 2Z"/>
	</svg>`,
);

export function adminBadge(): ProfileBadgeResponse {
	return {
		key: 'instance_admin',
		kind: 'instance_admin',
		label: i18n._(ADMIN_LABEL),
		asset: null,
		asset_url: ADMIN_ICON,
		aspect_ratio: null,
		caption: null,
		href: null,
	};
}

function instanceBadge(badge: InstanceBadge, baseUrl: string): ProfileBadgeResponse {
	return {
		key: customProfileBadgeKey(String(badge.id)),
		kind: 'custom',
		label: badge.name,
		asset: null,
		asset_url: new URL('/instance-badges/' + badge.imageKey, baseUrl).href,
		aspect_ratio: null,
		caption: null,
		href: null,
		details: badge.description ? {title: badge.name, lines: [badge.description]} : null,
	};
}

export function previewBadges(
	admin: boolean,
	custom: ReadonlyArray<InstanceBadge>,
	hiddenKeys: ReadonlyArray<string>,
	baseUrl: string,
): ProfileBadgePreviewResponse {
	const badges = [...(admin ? [adminBadge()] : []), ...custom.map((badge) => instanceBadge(badge, baseUrl))];
	const hidden = new Set(hiddenKeys);
	return {
		own_badges: badges.map((badge) => ({...badge, hidden: hidden.has(badge.key)})),
		profile_badges: badges.filter((badge) => !hidden.has(badge.key)),
	};
}
