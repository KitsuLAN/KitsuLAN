// SPDX-License-Identifier: AGPL-3.0-or-later

import {ChannelHeaderIcon} from '@app/features/channel/components/channel_header_components/ChannelHeaderIcon';
import {INBOX_DESCRIPTOR} from '@app/features/i18n/utils/CommonMessageDescriptors';
import {createNamedLoadableComponent} from '@app/features/platform/components/loadable/LoadableComponent';
import {InboxIcon} from '@app/features/ui/components/icons/InboxIcon';
import {usePopout} from '@app/features/ui/hooks/usePopout';
import {Popout} from '@app/features/ui/popover/PopoverPopout';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import type {ComponentProps} from 'react';

const InboxPopout = createNamedLoadableComponent<
	NonNullable<ComponentProps<typeof import('@app/features/messaging/components/popouts/InboxPopout').InboxPopout>>
>({
	displayName: 'InboxPopout',
	load: async () => (await import('@app/features/messaging/components/popouts/InboxPopout')).InboxPopout,
});

interface HeaderUtilityButtonProps {
	className?: string;
	'data-flx'?: string;
}

export const InboxButton = observer(({className, ...rest}: HeaderUtilityButtonProps) => {
	const {i18n} = useLingui();
	const {isOpen, openProps} = usePopout('inbox');
	return (
		<Popout
			data-flx="channel.channel-header-components.utility-buttons.inbox-button.popout"
			{...openProps}
			render={() => (
				<InboxPopout data-flx="channel.channel-header-components.utility-buttons.inbox-button.inbox-popout" />
			)}
			position="bottom-end"
			subscribeTo="INBOX_OPEN"
		>
			<ChannelHeaderIcon
				icon={InboxIcon}
				label={i18n._(INBOX_DESCRIPTOR)}
				className={className}
				isSelected={isOpen}
				aria-haspopup={true}
				aria-expanded={isOpen}
				keybindAction="chat_toggle_inbox"
				data-flx="channel.channel-header-components.utility-buttons.inbox-button.channel-header-icon"
				{...rest}
			/>
		</Popout>
	);
});
