// SPDX-License-Identifier: AGPL-3.0-or-later
import {Button} from '@app/features/ui/button/Button';
import {MessageAttachmentFlags} from '@fluxer/constants/src/ChannelConstants';
import {Trans} from '@lingui/react/macro';

export function MediaWarning({flags, onReveal}: {flags: number; onReveal: () => void}) {
	return (
		<Button variant="secondary" onClick={onReveal}>
			{flags & MessageAttachmentFlags.MEDIA_UNVERIFIED ? (
				<Trans>Could not check this file. Show anyway</Trans>
			) : (
				<Trans>Potentially sensitive media. Show anyway</Trans>
			)}
		</Button>
	);
}
