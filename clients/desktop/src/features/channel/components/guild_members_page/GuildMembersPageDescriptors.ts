// SPDX-License-Identifier: AGPL-3.0-or-later

import {msg} from '@lingui/core/macro';

export const COMMUNITY_CREATOR_DESCRIPTOR = msg({
	message: 'Community creator',
	comment:
		'Join source label on the community members page. Shown for the member who originally created the community.',
});
export const INVITE_NOUN_DESCRIPTOR = msg({
	message: 'Invite',
	context: 'invite-noun',
	comment: 'Join source label on the community members page. Shown when the member joined via an invite link.',
});
export const FROM_DIRECTORY_DESCRIPTOR = msg({
	message: 'Community directory',
	comment: 'Member joined from the instance community directory.',
});
export const FROM_HOME_DESCRIPTOR = msg({
	message: 'From home',
	comment: 'Member joined from the instance home page.',
});
export const VANITY_URL_DESCRIPTOR = msg({
	message: 'Vanity URL',
	comment:
		'Join source label on the community members page. Shown when the member joined via the community vanity URL.',
});
export const ALL_DESCRIPTOR = msg({
	message: 'All',
	comment: 'Date-range filter option meaning no time window is applied. Used on the community members page.',
});
