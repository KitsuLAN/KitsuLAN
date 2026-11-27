// SPDX-License-Identifier: AGPL-3.0-or-later

import styles from '@app/features/app/components/skeleton/AppSkeleton.module.css';
import KeybindManager from '@app/features/app/keybindings/KeybindManager';
import {useLocation} from '@app/features/platform/components/router/RouterReact';
import {WindowSkeletonView} from '@app/kitsulan/layout/WindowSkeletonView';
import {flxElementClassName} from '@app/lib/react';
import {observer} from 'mobx-react-lite';
import type React from 'react';
import {useLayoutEffect} from 'react';

interface AppSkeletonProps {
	readonly isExiting?: boolean;
	readonly onTransitionEnd?: React.TransitionEventHandler<HTMLElement>;
	readonly effectivePathname?: string;
}

// KitsuLAN: скелет — пустые регионы окна по раскладке, как заставка при запуске (Ш5.4в3, Р166);
// ручные скелеты рейла, колонок, беседы и страниц Fluxer ушли вместе с копиями раскладки.
export const AppSkeleton = observer(({isExiting = false, onTransitionEnd, effectivePathname}: AppSkeletonProps) => {
	const location = useLocation();
	const pathname = effectivePathname ?? location.pathname;
	useLayoutEffect(() => {
		if (isExiting) return;
		KeybindManager.suspend();
		return () => KeybindManager.resume();
	}, [isExiting]);
	return (
		<flx-app-skeleton
			className={flxElementClassName(styles.container, isExiting && styles.containerExiting)}
			aria-busy={isExiting ? undefined : 'true'}
			aria-hidden={isExiting || undefined}
			onTransitionEnd={onTransitionEnd}
			data-flx="app.skeleton.app-skeleton.container"
		>
			<WindowSkeletonView pathname={pathname} />
		</flx-app-skeleton>
	);
});
