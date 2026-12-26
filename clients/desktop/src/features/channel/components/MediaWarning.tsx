// SPDX-License-Identifier: AGPL-3.0-or-later
import {isSensitiveMediaBlocked, MediaWarningAccepted} from '@app/features/messaging/hooks/useMatureMedia';
import {Button} from '@app/features/ui/button/Button';
import {MessageAttachmentFlags} from '@fluxer/constants/src/ChannelConstants';
import {Trans} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {type ReactNode, useState} from 'react';

interface MediaWarningProps {
	flags: number;
	channelId?: string;
	children: ReactNode;
}

export const MediaWarning = observer(({flags, channelId, children}: MediaWarningProps) => {
	const [accepted, setAccepted] = useState(false);
	if (isSensitiveMediaBlocked(true, channelId)) return null;
	if (accepted) return <MediaWarningAccepted.Provider value={true}>{children}</MediaWarningAccepted.Provider>;
	return (
		<Button variant="secondary" onClick={() => setAccepted(true)}>
			{flags & MessageAttachmentFlags.MEDIA_UNVERIFIED ? (
				<Trans>Could not check this file. Show anyway</Trans>
			) : (
				<Trans>Potentially sensitive media. Show anyway</Trans>
			)}
		</Button>
	);
});
