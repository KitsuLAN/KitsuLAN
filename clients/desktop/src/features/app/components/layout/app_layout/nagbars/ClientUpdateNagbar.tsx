// SPDX-License-Identifier: AGPL-3.0-or-later
// KitsuLAN: полоса «вышла новая версия» (Р279) — состояние в `kitsulan/update/ClientUpdate`.

import {Nagbar} from '@app/features/app/components/layout/Nagbar';
import {NagbarButton} from '@app/features/app/components/layout/NagbarButton';
import {NagbarContent} from '@app/features/app/components/layout/NagbarContent';
import {NAGBAR_TONES, NagbarToneKind} from '@app/features/app/components/layout/NagbarTones';
import ClientUpdate from '@app/kitsulan/update/ClientUpdate';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useState} from 'react';

const UPDATE_READY = msg({
	message: 'A new version of KitsuLAN is out. Reload the page to switch to it.',
	comment: 'Banner when the server has a newer web client build than the open page.',
});
const UPDATE_SOON = msg({
	message: 'The server asks to update: the page reloads in {seconds} s.',
	comment: 'Banner with a countdown when the server admin asked all pages to update right away.',
});
const UPDATE_APP = msg({
	message: 'A new version of KitsuLAN is out. Update the app to switch to it.',
	comment: 'Banner in the desktop app, where reloading would bring back the same build: the app needs an update.',
});
const RELOAD = msg({message: 'Reload', comment: 'Button on the new version banner: reload the page now.'});

export const ClientUpdateNagbar = observer(({isMobile}: {isMobile: boolean}) => {
	const {i18n} = useLingui();
	const [dismissed, setDismissed] = useState(false);
	if (!ClientUpdate.outdated || dismissed) return null;
	const tone = NAGBAR_TONES[NagbarToneKind.MAINTENANCE];
	const urgent = ClientUpdate.countdown !== null;
	const message = ClientUpdate.inApp
		? i18n._(UPDATE_APP)
		: urgent
			? i18n._(UPDATE_SOON, {seconds: ClientUpdate.countdown})
			: i18n._(UPDATE_READY);
	const handleDismiss = urgent ? undefined : () => setDismissed(true);
	return (
		<Nagbar
			isMobile={isMobile}
			backgroundColor={tone.backgroundColor}
			textColor={tone.textColor}
			dismissible={!urgent}
			onDismiss={handleDismiss}
			data-flx="app.app-layout.nagbars.client-update-nagbar.nagbar"
		>
			<NagbarContent
				isMobile={isMobile}
				onDismiss={handleDismiss}
				message={message}
				actions={
					ClientUpdate.inApp ? undefined : (
						<NagbarButton
							isMobile={isMobile}
							onClick={ClientUpdate.reload}
							data-flx="app.app-layout.nagbars.client-update-nagbar.nagbar-button.reload"
						>
							{i18n._(RELOAD)}
						</NagbarButton>
					)
				}
				data-flx="app.app-layout.nagbars.client-update-nagbar.nagbar-content"
			/>
		</Nagbar>
	);
});
