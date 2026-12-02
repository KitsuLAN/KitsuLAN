// SPDX-License-Identifier: AGPL-3.0-or-later
// Флаг сквозного шифрования голосового канала (Ш7д, Р326) во вкладке «Обзор» настроек канала: его
// ставит тот, у кого есть право управлять каналом; смена заканчивает идущий звонок. Поле формы —
// `kitsulan_e2ee`, мост REST переводит его в `UpdateChannelRequest.e2ee`.

import type {FormInputs} from '@app/features/channel/components/modals/channel_tabs/channel_overview_tab/shared';
import {Switch} from '@app/features/ui/components/form/FormSwitch';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import type React from 'react';
import {Controller, type UseFormReturn} from 'react-hook-form';

const LABEL_DESCRIPTOR = msg({
	message: 'End-to-end encrypted calls',
	comment: 'Voice channel setting (KitsuLAN): turns on end-to-end encryption for calls in this voice channel.',
});
const DESCRIPTION_DESCRIPTOR = msg({
	message:
		'Only the participants know the keys: neither the server nor the media server can listen in, which the four emoji in the voice panel confirm. Changing this ends the call in progress.',
	comment:
		'Description under the end-to-end encrypted calls switch in voice channel settings (KitsuLAN). The four emoji are shown to every participant of an encrypted call.',
});

export const CallE2EESwitch: React.FC<{form: UseFormReturn<FormInputs>}> = ({form}) => {
	const {i18n} = useLingui();
	return (
		<Controller
			name="kitsulan_e2ee"
			control={form.control}
			render={({field}) => (
				<Switch
					label={i18n._(LABEL_DESCRIPTOR)}
					description={i18n._(DESCRIPTION_DESCRIPTOR)}
					value={field.value ?? false}
					onChange={field.onChange}
					data-flx="kitsulan.voice.call-e2ee-switch.change"
				/>
			)}
			data-flx="kitsulan.voice.call-e2ee-switch.controller"
		/>
	);
};
