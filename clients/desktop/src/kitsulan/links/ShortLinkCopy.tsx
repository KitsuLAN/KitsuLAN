// SPDX-License-Identifier: AGPL-3.0-or-later
// «Копировать короткую ссылку» в меню сообщения (Р340): ссылка `/s/<код>` на переход к сообщению.
//
// Ссылку сначала создаёт сервер, и только потом её можно положить в буфер обмена. Chromium пускает
// запись ещё несколько секунд после нажатия, WebKit (Safari, окно Tauri) — только в самом обработчике
// нажатия. Не вышло — окно со ссылкой и кнопкой «Скопировать»: там нажатие свежее.

import * as Modal from '@app/features/app/components/dialogs/Modal';
import type {Channel} from '@app/features/channel/models/Channel';
import type {Message} from '@app/features/messaging/models/MessagingMessage';
import {buildMessageJumpLink} from '@app/features/messaging/utils/MessageLinkUtils';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import * as TextCopyCommands from '@app/features/ui/commands/TextCopyCommands';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {CopyLinkField} from '@app/kitsulan/auth/CopyLinkField';
import {connectErrorText} from '@app/kitsulan/ErrorTexts';
import {createShortLink} from '@app/kitsulan/links/ShortLinks';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';

const MODAL_KEY = 'kitsulan-short-link-ready';

export const COPY_SHORT_MESSAGE_LINK_DESCRIPTOR = msg({
	message: 'Copy short link',
	comment:
		'Message context menu item next to "Copy message link": creates a short link https://<server>/s/<code> to the message and copies it.',
});
const SHORT_LINK_COPIED_DESCRIPTOR = msg({
	message: 'Short link copied',
	comment: 'Toast after a short link https://<server>/s/<code> was created and copied to the clipboard.',
});
const READY_TITLE = msg({
	message: 'Short link to the message',
	comment: 'Title of the window that shows a newly made short link to a message when it could not be copied at once (KitsuLAN).',
});
const READY_LABEL = msg({
	message: 'The link is ready:',
	comment: 'Label above the short link and its Copy button (KitsuLAN).',
});
const DONE = msg({message: 'Done', comment: 'Button that closes the short link window (KitsuLAN).'});

function ShortLinkReadyModal({link}: {link: string}) {
	const {i18n} = useLingui();
	const close = () => ModalCommands.popWithKey(MODAL_KEY);
	return (
		<Modal.Root size="small" centered onClose={close}>
			<Modal.Header title={i18n._(READY_TITLE)} />
			<Modal.Content>
				<Modal.ContentLayout>
					<CopyLinkField label={i18n._(READY_LABEL)} link={link} />
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button onClick={close}>{i18n._(DONE)}</Button>
			</Modal.Footer>
		</Modal.Root>
	);
}

async function copyShortLink(i18n: I18n, link: Promise<string>): Promise<void> {
	let url: string;
	try {
		url = await link;
	} catch (error) {
		ToastCommands.error(connectErrorText(error));
		return;
	}
	if (await TextCopyCommands.copy(i18n, url, true)) {
		ToastCommands.success(i18n._(SHORT_LINK_COPIED_DESCRIPTOR));
		return;
	}
	ModalCommands.popWithKey(MODAL_KEY);
	ModalCommands.pushWithKey(
		modal(() => <ShortLinkReadyModal link={url} />),
		MODAL_KEY,
	);
}

/** Короткая ссылка на переход к сообщению — в буфер обмена или окном. */
export function copyShortMessageLink(message: Message, i18n: I18n, channel: Channel | null): void {
	const jumpLink = new URL(
		buildMessageJumpLink({guildId: channel?.guildId, channelId: message.channelId, messageId: message.id}),
	);
	const path = `${jumpLink.pathname}${jumpLink.search}${jumpLink.hash}`;
	void copyShortLink(i18n, createShortLink({case: 'path', value: path}));
}
