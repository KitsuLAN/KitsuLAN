// SPDX-License-Identifier: AGPL-3.0-or-later

import {Routes} from '@app/app/Routes';
import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import * as Modal from '@app/features/app/components/dialogs/Modal';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {formatFileSize} from '@app/features/messaging/utils/FileUtils';
import * as ThemeCommands from '@app/features/theme/commands/ThemeCommands';
import styles from '@app/features/theme_settings/ThemesTab.module.css';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {getFormattingLocale} from '@app/features/user/utils/LocaleUtils';
import {linkApi} from '@app/kitsulan/links/ShortLinks';
import {useCopyLinkHandler} from '@app/lib/copy-link';
import type {SharedTheme} from '@kitsulan/proto/kitsulan/link/v1/link_pb';
import {Trans, useLingui} from '@lingui/react/macro';
import {useEffect, useState} from 'react';

function ThemeRow({theme, onRevoke}: {theme: SharedTheme; onRevoke: () => Promise<void>}) {
	const {i18n} = useLingui();
	const path = Routes.theme(theme.code);
	const copy = useCopyLinkHandler(new URL(path, RuntimeConfig.webAppBaseUrl).href, false);
	const locale = getFormattingLocale();
	const confirm = () => ModalCommands.push(modal(() => (
		<ConfirmModal
			title={<Trans>Revoke this theme link?</Trans>}
			description={<Trans>The link will stop working for everyone. Previously imported copies will remain.</Trans>}
			primaryText={<Trans>Revoke</Trans>}
			primaryVariant="danger"
			secondaryText={<Trans>Cancel</Trans>}
			onPrimary={onRevoke}
		/>
	)));
	return (
		<div className={styles.row}>
			<div className={styles.rowText}>
				<span className={styles.rowLabel}>
					{new Date(Number(theme.createdAtMs)).toLocaleString(locale)} · {formatFileSize(locale, theme.sizeBytes)}
				</span>
				<span className={styles.rowDescription}>{path}</span>
			</div>
			<div className={styles.rowControls}>
				<Button small variant="secondary" onClick={() => ThemeCommands.openAcceptModal(theme.code, i18n, RuntimeConfig.getSnapshot())}>
					<Trans>View CSS</Trans>
				</Button>
				<Button small variant="secondary" onClick={() => void copy()}><Trans>Copy link</Trans></Button>
				<Button small variant="danger" onClick={confirm}><Trans>Revoke</Trans></Button>
			</div>
		</div>
	);
}

export function SharedThemesModal() {
	const [themes, setThemes] = useState<Array<SharedTheme> | null>(null);
	const [failed, setFailed] = useState(false);
	const [attempt, setAttempt] = useState(0);
	useEffect(() => {
		const controller = new AbortController();
		setFailed(false);
		void linkApi().link.listSharedThemes({}, {signal: controller.signal}).then(
			({themes}) => setThemes(themes),
			() => {if (!controller.signal.aborted) setFailed(true);},
		);
		return () => controller.abort();
	}, [attempt]);
	const revoke = async (code: string) => {
		try {
			await linkApi().link.revokeSharedTheme({code});
			setThemes((current) => current?.filter((theme) => theme.code !== code) ?? null);
		} catch {
			setFailed(true);
		}
	};
	return (
		<Modal.Root size="medium" centered>
			<Modal.Header title={<Trans>Shared themes</Trans>} />
			<Modal.Content>
				{failed ? (
					<>
						<p role="alert"><Trans>Could not update theme links.</Trans></p>
						<Button onClick={() => setAttempt((n) => n + 1)}><Trans>Retry</Trans></Button>
					</>
				) : themes === null ? <Trans>Loading…</Trans> : themes.length === 0 ? (
					<Trans>You have no active theme links.</Trans>
				) : (
					<div className={styles.list} style={{containerType: 'inline-size', containerName: 'quick-css-settings'}}>
						{themes.map((theme) => <ThemeRow key={theme.code} theme={theme} onRevoke={() => revoke(theme.code)} />)}
					</div>
				)}
			</Modal.Content>
			<Modal.Footer>
				<Button variant="secondary" onClick={ModalCommands.pop}><Trans>Close</Trans></Button>
			</Modal.Footer>
		</Modal.Root>
	);
}
