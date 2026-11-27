// SPDX-License-Identifier: AGPL-3.0-or-later

import {bottomNavShown} from '@app/kitsulan/layout/WindowRoutes';

export interface MobileBottomNavVisibilityQuery {
	readonly mobileLayoutEnabled: boolean;
	readonly pathname: string;
}

export interface AppLoadingSkeletonVisibilityQuery {
	readonly booting: boolean;
	readonly isAuthenticated: boolean;
	readonly isAuthSessionInitialized: boolean;
	readonly shouldBypassGateway: boolean;
}

// KitsuLAN: правило — общее с раскладкой окна и заставкой (Ш5.4в3, Р166); главная инстанса — корневой
// экран телефона (Р174).
export function shouldShowMobileBottomNav({mobileLayoutEnabled, pathname}: MobileBottomNavVisibilityQuery): boolean {
	return mobileLayoutEnabled && bottomNavShown(pathname);
}

export function shouldShowLoadingSkeleton({
	booting,
	isAuthenticated,
	isAuthSessionInitialized,
	shouldBypassGateway,
}: AppLoadingSkeletonVisibilityQuery): boolean {
	if (shouldBypassGateway) {
		return false;
	}
	if (!isAuthenticated) {
		return false;
	}
	if (!isAuthSessionInitialized) {
		return true;
	}
	return booting;
}
