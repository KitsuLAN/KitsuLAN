// SPDX-License-Identifier: AGPL-3.0-or-later

import {type UserVoiceActivity, useUserVoiceActivities} from '@app/features/voice/hooks/useUserVoiceActivities';

export function useActiveFriendVoiceStates(): ReadonlyArray<UserVoiceActivity> {
	return useUserVoiceActivities().sort((a, b) => b.participantUsers.length - a.participantUsers.length);
}
