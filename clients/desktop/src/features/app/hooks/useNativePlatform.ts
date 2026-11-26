// SPDX-License-Identifier: AGPL-3.0-or-later

import {
	getNativePlatform,
	getNativePlatformSync,
	isDesktop,
	isNativeLinux,
	isNativeMacOS,
	isNativeWindows,
	type NativePlatform,
} from '@app/features/ui/utils/NativeUtils';
import {useEffect, useState} from 'react';

export interface NativePlatformState {
	platform: NativePlatform;
	isNative: boolean;
	isMacOS: boolean;
	isWindows: boolean;
	isLinux: boolean;
}

export const useNativePlatform = (): NativePlatformState => {
	const [platform, setPlatform] = useState<NativePlatform>(getNativePlatformSync);
	const isNative = isDesktop();
	useEffect(() => {
		if (!isNative) return;
		let cancelled = false;
		void getNativePlatform().then((value) => {
			if (!cancelled && value) {
				setPlatform(value);
			}
		});
		return () => {
			cancelled = true;
		};
	}, [isNative]);
	return {
		platform,
		isNative,
		isMacOS: isNative && isNativeMacOS(platform),
		isWindows: isNative && isNativeWindows(platform),
		isLinux: isNative && isNativeLinux(platform),
	};
};
