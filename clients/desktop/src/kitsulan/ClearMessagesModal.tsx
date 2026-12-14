// SPDX-License-Identifier: AGPL-3.0-or-later
import * as Modal from '@app/features/app/components/dialogs/Modal';
import {Endpoints} from '@app/features/app/constants/Endpoints';
import type {Channel} from '@app/features/channel/models/Channel';
import Guilds from '@app/features/guild/state/Guilds';
import {CANCEL_DESCRIPTOR} from '@app/features/i18n/utils/CommonMessageDescriptors';
import Permission from '@app/features/permissions/state/Permission';
import {http} from '@app/features/platform/transport/RestTransport';
import {DeleteIcon} from '@app/features/ui/action_menu/ContextMenuIcons';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {Input} from '@app/features/ui/components/form/FormInput';
import {Switch} from '@app/features/ui/components/form/FormSwitch';
import type {MenuItemType} from '@app/features/ui/menu_bottom_sheet/MenuBottomSheet';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {ChannelTypes, Permissions} from '@fluxer/constants/src/ChannelConstants';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {useState} from 'react';

const CLEAR = msg`Clear channel history`;
const WARNING = msg`This permanently deletes messages from everyone in this channel. Nested threads are unaffected.`;
const ALL = msg`Delete the entire history`;
const LATEST = msg`Number of recent messages (1–100)`;
const PINS = msg`Also delete pinned messages`;
const DONE = msg`Messages deleted: {count}`;
const FAILED = msg`Cleanup stopped. Messages already deleted: {count}`;

export function canDeleteOwnInGuildChannel(channel: Channel): boolean {
	return (
		KitsulanCapabilities.bulkMessages &&
		!!channel.guildId &&
		!Guilds.getGuild(channel.guildId)?.visiting &&
		(channel.isThread() ||
			channel.isThreadOnly() ||
			channel.isVoiceLike() ||
			channel.type === ChannelTypes.GUILD_TEXT ||
			channel.type === ChannelTypes.GUILD_ANNOUNCEMENT)
	);
}

export function clearMessagesItem(channel: Channel, i18n: I18n, onClose: () => void): MenuItemType | null {
	if (
		!canDeleteOwnInGuildChannel(channel) ||
		channel.isThreadOnly() ||
		!Permission.can(Permissions.MANAGE_MESSAGES | Permissions.READ_MESSAGE_HISTORY | Permissions.VIEW_CHANNEL, channel)
	) {
		return null;
	}
	return {
		id: 'clear-channel-history',
		icon: <DeleteIcon size={20} />,
		label: i18n._(CLEAR),
		danger: true,
		onClick: () =>
			ModalCommands.runAfterBottomSheetClose(onClose, () => {
				ModalCommands.push(ModalCommands.modal(() => <ClearMessagesModal channel={channel} />));
			}),
	};
}

function ClearMessagesModal({channel}: {channel: Channel}) {
	const {i18n} = useLingui();
	const [all, setAll] = useState(false);
	const [latest, setLatest] = useState('10');
	const [pins, setPins] = useState(false);
	const [busy, setBusy] = useState(false);
	const [count, setCount] = useState(0);
	const valid = all || (/^\d+$/.test(latest) && Number(latest) >= 1 && Number(latest) <= 100);
	const submit = async () => {
		if (busy || !valid) return;
		setBusy(true);
		const key = ModalCommands.getTopModalKey();
		let deleted = 0;
		let before = '0';
		try {
			do {
				const response = await http.post<{deleted_count: number; next_before_id: string}>(
					Endpoints.CHANNEL_MESSAGES_CLEAR(channel.id),
					{body: {latest: all ? null : Number(latest), include_pinned: pins, before_id: before}},
				);
				deleted += response.body.deleted_count;
				setCount(deleted);
				before = response.body.next_before_id;
			} while (all && before !== '0');
			ToastCommands.createToast({type: 'success', children: i18n._(DONE, {count: deleted})});
		} catch {
			ToastCommands.createToast({type: 'error', children: i18n._(FAILED, {count: deleted})});
		} finally {
			if (key) ModalCommands.popWithKey(key);
		}
	};
	return (
		<Modal.Root size="small" centered onClose={busy ? () => {} : undefined}>
			<Modal.Header title={i18n._(CLEAR)} hideCloseButton={busy} />
			<Modal.Content>
				<Modal.ContentLayout>
					<strong>#{channel.name}</strong>
					<Modal.Description>{i18n._(WARNING)}</Modal.Description>
					<Switch label={i18n._(ALL)} value={all} onChange={setAll} disabled={busy} />
					{!all && (
						<Input
							label={i18n._(LATEST)}
							type="number"
							min={1}
							max={100}
							step={1}
							value={latest}
							onChange={(event) => setLatest(event.target.value)}
							disabled={busy}
						/>
					)}
					<Switch label={i18n._(PINS)} value={pins} onChange={setPins} disabled={busy} />
					{busy && <div role="status">{i18n._(DONE, {count})}</div>}
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button variant="secondary" disabled={busy} onClick={() => ModalCommands.pop()}>
					{i18n._(CANCEL_DESCRIPTOR)}
				</Button>
				<Button variant="danger" disabled={!valid || busy} submitting={busy} onClick={submit}>
					{i18n._(CLEAR)}
				</Button>
			</Modal.Footer>
		</Modal.Root>
	);
}
