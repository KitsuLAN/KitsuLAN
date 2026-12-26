// SPDX-License-Identifier: AGPL-3.0-or-later
// Окно аккаунта по раскладке (Ш5.4в3, Р163–Р165): внешнюю сетку Fluxer рисует дерево из
// `LayoutStore`. Регионы окна: рейл, колонка каналов или личных (слот — её отдают варианты
// сообщества, личных и избранного), страница в рамке, полосы предупреждений (свои и сообщества —
// слотом), панель пользователя. Ширины рейла и колонки каналов уходят в переменные CSS, которыми
// меряют себя компоненты Fluxer. На телефоне — экран по маршруту; без региона страницы маршрут
// всё равно смонтирован (скрыто): он отдаёт колонку каналов слотом.

import {type MobilePaneRoute, useMobileChatPager} from '@app/features/app/components/layout/MobileChatPager';
import MobileLayout from '@app/features/ui/state/MobileLayout';
import LayoutStore from '@app/kitsulan/layout/LayoutStore';
import {rem, viewportThemeWidth} from '@app/kitsulan/layout/FlexStyle';
import {LayoutView} from '@app/kitsulan/layout/LayoutView';
import {RegionHost, regionFilled} from '@app/kitsulan/layout/RegionSlots';
import styles from '@app/kitsulan/layout/WindowLayout.module.css';
import type {WindowScreen} from '@app/kitsulan/layout/WindowRoutes';
import type {WindowRegion} from '@kitsulan/layout/src/LayoutRegions';
import {type ResolvedBox, resolveLevel, visibleRegions} from '@kitsulan/layout/src/ResolveLayout';
import {observer} from 'mobx-react-lite';
import {type CSSProperties, type ReactNode, useEffect, useRef, useState} from 'react';

interface WindowLayoutProps {
	/** Классы Fluxer для переменных (запас под нижнюю навигацию телефона). */
	readonly className?: string;
	/** Звонок во весь экран: только страница. */
	readonly fullscreen: boolean;
	/** Экран телефона по маршруту (`windowScreen`): `list` — рейл и колонка, `chat` — страница, `home` — рейл и главная. */
	readonly screen: WindowScreen;
	readonly mobilePane?: MobilePaneRoute | null;
	readonly rail: ReactNode;
	readonly nagbars: ReactNode;
	readonly content: ReactNode;
	readonly userArea: ReactNode;
}

function findRegion(box: ResolvedBox, region: WindowRegion): ResolvedBox | null {
	if (box.region === region) return box;
	for (const child of box.children) {
		const found = findRegion(child, region);
		if (found !== null) return found;
	}
	return null;
}

function fixedPx(box: ResolvedBox | null): number | null {
	return box !== null && box.size.kind === 'fixed' ? box.size.px : null;
}

/** Ширина окна в пикселях темы при масштабе 100 % — для `hide-below`; следит за размером окна. */
export function useViewportThemeWidth(): number {
	const [width, setWidth] = useState(viewportThemeWidth);
	useEffect(() => {
		const update = () => setWidth(viewportThemeWidth());
		window.addEventListener('resize', update);
		return () => window.removeEventListener('resize', update);
	}, []);
	return width;
}

export const WindowLayout = observer(
	({className, fullscreen, screen, mobilePane = null, rail, nagbars, content, userArea}: WindowLayoutProps) => {
		const viewportWidth = useViewportThemeWidth();
		const phone = MobileLayout.enabled;
		const layoutRef = useRef<HTMLDivElement>(null);
		const pager = useMobileChatPager(layoutRef, mobilePane);
		if (fullscreen) {
			return <div className={[styles.window, styles.fullscreen, className].join(' ')}>{content}</div>;
		}

		const tree = resolveLevel(LayoutStore.document.window, {
			formFactor: phone ? 'phone' : 'desktop',
			viewportWidth,
			screen: mobilePane ? 'list' : screen,
			deltas: LayoutStore.deltas,
		});
		const shown = visibleRegions(tree);
		const railPx = fixedPx(findRegion(tree, 'guild-rail'));
		const sidebarPx = fixedPx(findRegion(tree, 'sidebar'));
		const style = {
			'--layout-user-area-overlay-height': '0px',
			...(railPx !== null ? {'--layout-guild-list-width': rem(railPx)} : {}),
			...(sidebarPx !== null ? {'--layout-sidebar-width': rem(sidebarPx)} : {}),
		} as CSSProperties;

		const render = (region: string): ReactNode | undefined => {
			switch (region as WindowRegion) {
				case 'guild-rail':
					return rail;
				case 'sidebar':
					return <RegionHost region="sidebar" className={styles.slot} />;
				case 'nagbars':
					return (
						<div className={styles.nagbars}>
							{nagbars}
							<RegionHost region="nagbars" className={styles.nagbarSlot} />
						</div>
					);
				case 'content':
					return content;
				case 'user-area':
					// Мало места (главная без колонки, узкое место темы) — сжатая панель: аватар и меню (Р178).
					return userArea === null ? null : <div className={styles.userArea}>{userArea}</div>;
				default:
					return undefined;
			}
		};

		// The route supplies the sidebar through RegionSlot even while the chat is offscreen.
		if (mobilePane) {
			return (
				<div className={[styles.window, className].join(' ')} style={style} data-kitsulan-window-layout>
					{render('nagbars')}
					<div ref={layoutRef} className={styles.panes}>
						<div className={styles.list} inert={mobilePane.chat}>
							<LayoutView
								box={tree}
								axis="column"
								render={(region) => region === 'guild-rail' || region === 'sidebar' ? render(region) : null}
								isEmpty={(region) => region !== 'guild-rail' && (region !== 'sidebar' || !regionFilled('sidebar'))}
							/>
						</div>
						<div
							ref={pager.pagerRef}
							className={[styles.mobilePager, !mobilePane.chat ? styles.mobilePagerIdle : '',
								pager.swipeInActive ? styles.mobilePagerSwipeIn : ''].join(' ')}
							data-flx="app.guilds-layout.mobile-pager"
							inert={!mobilePane.chat}
						>
							<div className={styles.mobilePagerSpacer} />
							<div ref={pager.slotRef} className={styles.mobilePagerSlot}>{content}</div>
						</div>
					</div>
				</div>
			);
		}

		return (
			<div className={[styles.window, className].join(' ')} style={style} data-kitsulan-window-layout>
				<LayoutView box={tree} axis="column" render={render} isEmpty={(region) => region === 'sidebar' && !regionFilled('sidebar')} />
				{/* Экран без страницы (телефон, список): маршрут смонтирован скрыто — он отдаёт колонку слотом. */}
				{!shown.includes('content') && (
					<div hidden className={styles.offscreen}>
						{content}
					</div>
				)}
			</div>
		);
	},
);
