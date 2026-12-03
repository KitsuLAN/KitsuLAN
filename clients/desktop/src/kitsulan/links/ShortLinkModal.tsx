// SPDX-License-Identifier: AGPL-3.0-or-later
// Окно «Короткая ссылка» (Р340): из меню «+» поля ввода, когда администратор включил короткие ссылки
// на чужие сайты. Адрес своего сервера сокращается всегда — как путь, без предупреждения при открытии.

import * as Modal from '@app/features/app/components/dialogs/Modal';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {Input} from '@app/features/ui/components/form/FormInput';
import {CopyLinkField} from '@app/kitsulan/auth/CopyLinkField';
import {connectErrorDetails} from '@app/kitsulan/ErrorTexts';
import styles from '@app/kitsulan/links/ShortLinks.module.css';
import {createShortLink} from '@app/kitsulan/links/ShortLinks';
import type {ShortLink} from '@kitsulan/proto/kitsulan/link/v1/link_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {type FormEvent, useState} from 'react';

const MODAL_KEY = 'kitsulan-short-link';

export const SHORT_LINK_DESCRIPTOR = msg({
	message: 'Short link',
	comment: 'Title of the window that shortens a web address, and the plus menu item next to the message box that opens it (KitsuLAN).',
});
const DESCRIPTION = msg({
	message:
		'Paste a web address to get a short link on this server. Before opening a link to another site, people see where it leads and who made it. Links to other sites last 30 days.',
	comment: 'Explanation in the short link window (KitsuLAN).',
});
const ADDRESS = msg({message: 'Web address', comment: 'Field label in the short link window (KitsuLAN).'});
const SHORTEN = msg({message: 'Shorten', comment: 'Button in the short link window (KitsuLAN): creates the short link.'});
const CLOSE = msg({message: 'Close', comment: 'Button in the short link window (KitsuLAN).'});
const RESULT = msg({message: 'Short link:', comment: 'Label above the created short link and its Copy button (KitsuLAN).'});
const BAD_ADDRESS = msg({
	message: 'Enter a full address that starts with https:// or http://.',
	comment: 'Error in the short link window (KitsuLAN) when the text is not a web address.',
});

/**
 * Цель по тексту человека: адрес своего сервера — путем, чужой сайт — адресом. `URL` браузера приводит
 * имя к виду для сети (IDN — punycode), его ядро и проверит.
 */
function targetOf(text: string): ShortLink['target'] | null {
	let url: URL;
	try {
		url = new URL(text.trim());
	} catch {
		return null;
	}
	if (url.protocol !== 'https:' && url.protocol !== 'http:') return null;
	if (url.origin === new URL(RuntimeConfig.webAppEndpoint).origin) {
		return {case: 'path', value: `${url.pathname}${url.search}${url.hash}`};
	}
	return {case: 'url', value: url.href};
}

function ShortLinkModal() {
	const {i18n} = useLingui();
	const [text, setText] = useState('');
	const [busy, setBusy] = useState(false);
	const [error, setError] = useState<string | null>(null);
	const [link, setLink] = useState<string | null>(null);

	const close = () => ModalCommands.popWithKey(MODAL_KEY);

	const submit = async (event?: FormEvent) => {
		event?.preventDefault();
		const target = targetOf(text);
		if (target === null) {
			setError(i18n._(BAD_ADDRESS));
			return;
		}
		setBusy(true);
		setError(null);
		try {
			setLink(await createShortLink(target));
		} catch (cause) {
			setError(connectErrorDetails(cause));
		} finally {
			setBusy(false);
		}
	};

	return (
		<Modal.Root size="small" centered onClose={close}>
			<Modal.Header title={i18n._(SHORT_LINK_DESCRIPTOR)} />
			<Modal.Content>
				<Modal.ContentLayout>
					<Modal.Description>{i18n._(DESCRIPTION)}</Modal.Description>
					<form className={styles.fields} onSubmit={submit}>
						<Input
							label={i18n._(ADDRESS)}
							value={text}
							placeholder="https://example.com/…"
							autoFocus
							spellCheck={false}
							autoCapitalize="none"
							autoCorrect="off"
							disabled={busy}
							error={error}
							onChange={(event) => {
								setText(event.target.value);
								setLink(null);
								setError(null);
							}}
						/>
						{link !== null && <CopyLinkField label={i18n._(RESULT)} link={link} />}
					</form>
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button variant="secondary" onClick={close}>
					{i18n._(CLOSE)}
				</Button>
				<Button onClick={() => void submit()} disabled={busy || text.trim() === ''}>
					{i18n._(SHORTEN)}
				</Button>
			</Modal.Footer>
		</Modal.Root>
	);
}

export function openShortLinkModal(): void {
	ModalCommands.popWithKey(MODAL_KEY);
	ModalCommands.pushWithKey(
		modal(() => <ShortLinkModal />),
		MODAL_KEY,
	);
}
