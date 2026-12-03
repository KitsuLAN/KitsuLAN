// SPDX-License-Identifier: AGPL-3.0-or-later
// Свои короткие ссылки (Р340) — в «Конфиденциальности»: куда ведёт, когда создана и до какого числа
// живёт; «Удалить» — ссылка перестаёт открываться у всех.

import {SettingsTabSection} from '@app/features/app/components/dialogs/shared/SettingsTabLayout';
import {Button, ButtonVariant} from '@app/features/ui/button/Button';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {connectErrorText} from '@app/kitsulan/ErrorTexts';
import styles from '@app/kitsulan/links/ShortLinks.module.css';
import {linkApi, shortLinkTarget, shortLinkUrl} from '@app/kitsulan/links/ShortLinks';
import type {ShortLink} from '@kitsulan/proto/kitsulan/link/v1/link_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {type ReactElement, useCallback, useEffect, useState} from 'react';

const TITLE = msg({message: 'Short links', comment: 'Settings section title (KitsuLAN): the short links you made.'});
const TEXT = msg({
	message:
		'Short links you made: to messages and, if the server allows it, to other sites. A deleted link stops opening for everyone.',
	comment: 'Settings section description (KitsuLAN) above the list of your short links.',
});
const EMPTY = msg({
	message: 'No short links yet. Make one with "Copy short link" in a message menu.',
	comment: 'Settings (KitsuLAN): the list of your short links is empty.',
});
const CREATED = msg({message: 'Made {date}', comment: 'Settings (KitsuLAN): when a short link was made.'});
const CREATED_UNTIL = msg({
	message: 'Made {date}, works until {until}',
	comment: 'Settings (KitsuLAN): when a short link to another site was made and until when it opens.',
});
const DELETE = msg({message: 'Delete', comment: 'Button next to a short link in settings (KitsuLAN).'});

function date(ms: bigint, locale: string): string {
	return new Date(Number(ms)).toLocaleDateString(locale, {day: 'numeric', month: 'long', year: 'numeric'});
}

export function ShortLinksSection(): ReactElement {
	const {i18n} = useLingui();
	const [links, setLinks] = useState<ReadonlyArray<ShortLink> | null>(null);
	const [error, setError] = useState<string | null>(null);
	const [deleting, setDeleting] = useState<string | null>(null);

	const load = useCallback(() => {
		linkApi()
			.link.listShortLinks({})
			.then(
				(reply) => setLinks(reply.links),
				(cause: unknown) => setError(connectErrorText(cause)),
			);
	}, []);

	useEffect(load, [load]);

	const remove = async (code: string) => {
		setDeleting(code);
		try {
			await linkApi().link.deleteShortLink({code});
			setLinks((current) => current?.filter((link) => link.code !== code) ?? null);
		} catch (cause) {
			ToastCommands.error(connectErrorText(cause));
		} finally {
			setDeleting(null);
		}
	};

	return (
		<SettingsTabSection
			title={i18n._(TITLE)}
			description={i18n._(TEXT)}
			data-flx="kitsulan.links.short-links-section"
		>
			{error !== null && <p className={styles.error}>{error}</p>}
			{links !== null && links.length === 0 && <p className={styles.empty}>{i18n._(EMPTY)}</p>}
			{links !== null && links.length > 0 && (
				<ul className={styles.list}>
					{links.map((link) => {
						const made = date(link.createdAtMs, i18n.locale);
						return (
							<li key={link.code} className={styles.item}>
								<div className={styles.text}>
									<span className={styles.short}>{shortLinkUrl(link.code)}</span>
									<span className={styles.target} title={shortLinkTarget(link)}>
										→ {shortLinkTarget(link)}
									</span>
									<span className={styles.meta}>
										{link.expiresAtMs > 0n
											? i18n._(CREATED_UNTIL, {date: made, until: date(link.expiresAtMs, i18n.locale)})
											: i18n._(CREATED, {date: made})}
									</span>
								</div>
								<Button
									variant={ButtonVariant.SECONDARY}
									small
									fitContent
									disabled={deleting === link.code}
									onClick={() => void remove(link.code)}
								>
									{i18n._(DELETE)}
								</Button>
							</li>
						);
					})}
				</ul>
			)}
		</SettingsTabSection>
	);
}
