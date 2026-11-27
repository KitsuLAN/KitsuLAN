// SPDX-License-Identifier: AGPL-3.0-or-later
// Домик вверху рейла (Р167, Р174): главная инстанса. Полоска слева — выбрана, наведение или «новое на
// главной» (Р115, вне счётчиков). Оформление — как у кнопки личных Fluxer (`FluxerButton`).

import styles from '@app/features/app/components/layout/GuildsLayout.module.css';
import {resolveGuildListIndicatorBarTarget} from '@app/features/app/components/layout/sidebar_nav/GuildListIndicator';
import {useHover} from '@app/features/app/hooks/useHover';
import {useMergeRefs} from '@app/features/app/hooks/useMergeRefs';
import * as RouterUtils from '@app/features/navigation/utils/RouterUtils';
import {useLocation} from '@app/features/platform/components/router/RouterReact';
import FocusRing from '@app/features/ui/focus_ring/FocusRing';
import {Tooltip} from '@app/features/ui/tooltip/Tooltip';
import {HOME_PATH, isHomePath} from '@app/kitsulan/home/HomeRoutes';
import HomeStore from '@app/kitsulan/home/HomeStore';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {HouseIcon} from '@phosphor-icons/react';
import {clsx} from 'clsx';
import {AnimatePresence, motion} from 'framer-motion';
import {observer} from 'mobx-react-lite';
import {useRef} from 'react';

const HOME = msg({message: 'Home', comment: 'Instance home page button at the top of the community rail.'});

export const HomeRailButton = observer(() => {
	const {i18n} = useLingui();
	const location = useLocation();
	const [hoverRef, isHovering] = useHover();
	const buttonRef = useRef<HTMLButtonElement | null>(null);
	const iconRef = useRef<HTMLDivElement | null>(null);
	const mergedRef = useMergeRefs([buttonRef, hoverRef]);
	const isSelected = isHomePath(location.pathname);
	const indicatorTarget = resolveGuildListIndicatorBarTarget({isSelected, showHoverState: isHovering});
	return (
		<Tooltip position="right" size="large" text={i18n._(HOME)}>
			<FocusRing offset={-2} focusTarget={buttonRef} ringTarget={iconRef}>
				<button
					type="button"
					className={styles.fluxerButton}
					aria-label={i18n._(HOME)}
					aria-current={isSelected ? 'page' : undefined}
					data-guild-list-focus-item="true"
					onClick={() => RouterUtils.transitionTo(HOME_PATH)}
					ref={mergedRef}
					data-flx="kitsulan.rail.home-button"
				>
					<AnimatePresence>
						{(isSelected || isHovering || HomeStore.hasNews) && (
							<div className={styles.guildIndicator}>
								<motion.span
									className={styles.guildIndicatorBar}
									initial={false}
									animate={indicatorTarget}
									exit={{opacity: 0, height: 0}}
									transition={{duration: 0.2, ease: [0.25, 0.1, 0.25, 1]}}
								/>
							</div>
						)}
					</AnimatePresence>
					<div className={styles.relative}>
						<motion.div
							ref={iconRef}
							className={clsx(styles.fluxerButtonIcon, isSelected && styles.fluxerButtonIconSelected)}
							animate={{borderRadius: isSelected || isHovering ? '30%' : '50%'}}
							initial={false}
							transition={{duration: 0.07, ease: 'easeOut'}}
						>
							<HouseIcon weight="fill" className={styles.messageBubbleIcon} />
						</motion.div>
					</div>
				</button>
			</FocusRing>
		</Tooltip>
	);
});
