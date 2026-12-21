// SPDX-License-Identifier: AGPL-3.0-or-later
import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {modal, pushAfterBottomSheetClose} from '@app/features/ui/commands/ModalCommands';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';

export const MY_PASSES = msg`Revoke my torrent passes`;
export const THEIR_PASSES = msg`Revoke member’s torrent passes`;
const GUILD = msg`All existing torrent passes for this member in this community will stop working. This will not disconnect existing peer connections or prevent new passes.`;
const DIRECT = msg`Revoke all your torrent passes for this conversation? Existing peer connections will remain active.`;
const REVOKE = msg`Revoke passes`;
const PENDING = msg`Revocation queued. The storage node has not confirmed it yet.`;
const DONE = msg`Torrent passes revoked.`;
const FAILED = msg`Could not revoke torrent passes.`;

export function revokePasses(
	i18n: I18n,
	close: () => void,
	target: {guildId: string; userId?: string} | {channelId: string},
): void {
	const guild = 'guildId' in target;
	const request = guild
		? {guildId: BigInt(target.guildId), userId: BigInt(target.userId ?? '0')}
		: {channelId: BigInt(target.channelId)};
	pushAfterBottomSheetClose(
		close,
		modal(() => (
			<ConfirmModal
				title={i18n._(guild && target.userId ? THEIR_PASSES : MY_PASSES)}
				description={i18n._(guild ? GUILD : DIRECT)}
				primaryVariant="danger"
				primaryText={i18n._(REVOKE)}
				onPrimary={async () => {
					try {
						const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
						const {pending} = await api.message.revokeSwarmPasses(request);
						if (pending) ToastCommands.error(i18n._(PENDING));
						else ToastCommands.success(i18n._(DONE));
					} catch {
						ToastCommands.error(i18n._(FAILED));
					}
				}}
			/>
		)),
	);
}
