// SPDX-License-Identifier: AGPL-3.0-or-later

import * as UserProfileCommands from '@app/features/user/commands/UserProfileCommands';
import type {Profile} from '@app/features/user/models/Profile';
import UserProfile from '@app/features/user/state/UserProfile';
import {useEffect, useState} from 'react';

interface UseUserProfileSurfaceStateOptions {
	userId: string;
	guildId?: string;
	enabled: boolean;
	fallbackProfile: Profile | null;
	onError?: (error: unknown) => void;
}

interface UserProfileSurfaceState {
	profile: Profile | null;
	profileLoadError: boolean;
	isProfileLoading: boolean;
	showProfileSkeleton: boolean;
}

export function useUserProfileSurfaceState({
	userId,
	guildId,
	enabled,
	fallbackProfile,
	onError,
}: UseUserProfileSurfaceStateOptions): UserProfileSurfaceState {
	// Read from the observable cache on every render. A revoked profile must
	// disappear immediately, including while its replacement is in flight.
	const cached = enabled ? UserProfile.getProfile(userId, guildId) : null;
	const [failedKey, setFailedKey] = useState<string | null>(null);
	const key = JSON.stringify([userId, guildId]);
	const profileLoadError = enabled && !cached && failedKey === key;
	const profile = !enabled || profileLoadError ? fallbackProfile : cached;
	const isProfileLoading = enabled && !profile;

	useEffect(() => {
		if (!enabled || cached) {
			setFailedKey(null);
			return;
		}
		let cancelled = false;
		void UserProfileCommands.fetch(userId, guildId).catch((error) => {
			if (!cancelled) {
				setFailedKey(key);
				onError?.(error);
			}
		});
		return () => {
			cancelled = true;
		};
	}, [enabled, cached, guildId, onError, userId, key]);

	return {profile, profileLoadError, isProfileLoading, showProfileSkeleton: isProfileLoading};
}
