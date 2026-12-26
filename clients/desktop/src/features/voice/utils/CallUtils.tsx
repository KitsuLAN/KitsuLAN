// SPDX-License-Identifier: AGPL-3.0-or-later

import Channels from '@app/features/channel/state/Channels';
import Users from '@app/features/user/state/Users';
import {useState} from 'react';
import Accessibility from '@app/features/accessibility/state/Accessibility';
import {showDmActionErrorModal} from '@app/features/app/components/alerts/DmActionErrorModal';
import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import * as PrivateChannelCommands from '@app/features/channel/commands/PrivateChannelCommands';
import {
	START_VIDEO_CALL_DESCRIPTOR,
	START_VOICE_CALL_DESCRIPTOR,
} from '@app/features/i18n/utils/CommonMessageDescriptors';
import {Logger} from '@app/features/platform/utils/AppLogger';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import * as CallCommands from '@app/features/voice/commands/CallCommands';
import {CallNotRingableModal} from '@app/features/voice/components/alerts/CallNotRingableModal';
import VoiceP2pConsent from '@app/features/voice/state/VoiceP2pConsent';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';

const ARE_YOU_SURE_YOU_WANT_TO_START_A_DESCRIPTOR = msg({
	message: 'Start a video call?',
	comment: 'Confirm dialog body before starting a 1:1 video call.',
});
const ARE_YOU_SURE_YOU_WANT_TO_START_A_2_DESCRIPTOR = msg({
	message: 'Start a voice call?',
	comment: 'Confirm dialog body before starting a 1:1 voice call.',
});
const SILENT_CALL_HINT = msg({message: 'Hold Shift while clicking the call button to start without ringing.'});
const SILENT_CALL_NOTICE = msg({message: 'Connecting without ringing'});
const logger = new Logger('CallUtils');

export interface CallStartConfirmationOptions {
	silent?: boolean;
	kind?: 'voice' | 'video';
	showSilentCallTip?: boolean;
}

export interface CallStartConfirmationEvent {
	shiftKey?: boolean;
}

export function getCallStartRequestOptions(
	event?: CallStartConfirmationEvent | null,
	options: Pick<CallStartConfirmationOptions, 'kind'> = {},
): CallStartConfirmationOptions {
	return {
		...options,
		silent: Boolean(event?.shiftKey),
		showSilentCallTip: true,
	};
}

async function checkAndStartCall(i18n: I18n, channelId: string, kind: 'voice' | 'video', selected?: Array<string>): Promise<boolean> {
	try {
		const {ringable} = await CallCommands.checkCallEligibility(channelId);
		if (!ringable) {
			ModalCommands.push(
				modal(() => <CallNotRingableModal data-flx="voice.call-utils.check-and-start-call.call-not-ringable-modal" />),
			);
			return false;
		}
		CallCommands.startCall(channelId, selected, kind);
		if (selected?.length === 0) {
			ToastCommands.createToast({type: 'info', children: i18n._(SILENT_CALL_NOTICE)});
		}
		return true;
	} catch (error) {
		logger.error('Failed to check call eligibility:', error);
		return false;
	}
}

function GroupCallDialog({channelId, ids, title, i18n, kind, showSilentCallTip}: {
	kind: 'voice' | 'video';
	channelId: string;
	ids: Array<string>;
	title: string;
	i18n: I18n;
	showSilentCallTip: boolean;
}) {
	const ru = i18n.locale.startsWith('ru');
	const [selected, setSelected] = useState(ids);
	return (
		<ConfirmModal
			title={title}
			description={
				<span style={{display: 'grid', gap: 10}}>
					{ru ? 'Кому позвонить? Учитываются настройки каждого участника.' : 'Who should ring? Each member’s call settings apply.'}
					{showSilentCallTip && <span>{i18n._(SILENT_CALL_HINT)}</span>}
					<label>
						<input type="checkbox" checked={!selected.length} onChange={() => setSelected(selected.length ? [] : ids)} />
						{ru ? ' Начать без вызова' : ' Start quietly'}
					</label>
					<span style={{display: 'grid', gap: 8, maxHeight: '40vh', overflowY: 'auto'}}>
						{ids.map((id) => (
							<label key={id} style={{overflowWrap: 'anywhere'}}>
								<input type="checkbox" checked={selected.includes(id)}
									onChange={() => setSelected((prev) => prev.includes(id) ? prev.filter((v) => v !== id) : [...prev, id])} />
								{' '}{Users.getUser(id)?.username ?? id}
							</label>
						))}
					</span>
				</span>
			}
			primaryText={selected.length ? title : ru ? 'Начать без вызова' : 'Start quietly'}
			primaryVariant="primary"
			onPrimary={async () => { await checkAndStartCall(i18n, channelId, kind, selected); }}
		/>
	);
}

export async function requestStartCall(
	i18n: I18n,
	channelId: string,
	options: CallStartConfirmationOptions = {},
): Promise<void> {
	const {silent = false, kind = 'voice', showSilentCallTip = false} = options;
	VoiceP2pConsent.revoke(channelId);
	if (silent) {
		// An omitted selection rings everyone. An empty selection only joins voice.
		await checkAndStartCall(i18n, channelId, kind, []);
		return;
	}
	const channel = Channels.getChannel(channelId);
	if (channel?.isGroupDM()) {
		const ids = channel.recipientIds.filter((id) => id !== Users.getCurrentUser()?.id);
		const title = i18n._(kind === 'video' ? START_VIDEO_CALL_DESCRIPTOR : START_VOICE_CALL_DESCRIPTOR);
		ModalCommands.push(
			modal(() => (
				<GroupCallDialog channelId={channelId} ids={ids} title={title} i18n={i18n} kind={kind} showSilentCallTip={showSilentCallTip} />
			)),
		);
		return;
	}
	if (!Accessibility.confirmBeforeStartingCalls) {
		await checkAndStartCall(i18n, channelId, kind);
		return;
	}
	const isVideoCall = kind === 'video';
	const getTitle = () => (isVideoCall ? i18n._(START_VIDEO_CALL_DESCRIPTOR) : i18n._(START_VOICE_CALL_DESCRIPTOR));
	ModalCommands.push(
		modal(() => (
			<ConfirmModal
				title={getTitle()}
				description={
					<>
						{i18n._(isVideoCall ? ARE_YOU_SURE_YOU_WANT_TO_START_A_DESCRIPTOR : ARE_YOU_SURE_YOU_WANT_TO_START_A_2_DESCRIPTOR)}
						{showSilentCallTip && <><br />{i18n._(SILENT_CALL_HINT)}</>}
					</>
				}
				primaryText={getTitle()}
				primaryVariant="primary"
				onPrimary={async () => {
					await checkAndStartCall(i18n, channelId, kind);
				}}
				data-flx="voice.call-utils.request-start-call.confirm-modal"
			/>
		)),
	);
}

export async function startCallWithUser(
	i18n: I18n,
	userId: string,
	options: CallStartConfirmationOptions = {},
): Promise<void> {
	try {
		const channelId = await PrivateChannelCommands.ensureDMChannel(userId);
		await requestStartCall(i18n, channelId, options);
	} catch (error) {
		logger.error('Failed to start call:', error);
		showDmActionErrorModal(error);
	}
}
