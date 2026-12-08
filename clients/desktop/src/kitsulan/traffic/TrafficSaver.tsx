// SPDX-License-Identifier: AGPL-3.0-or-later
// Экономия трафика (Р367, шаг 5): вкладка «Настройки приложения → Экономия трафика» — «Выкл», «Вкл»,
// «Авто», что действует сейчас и что режим меняет, — и значок в панели пользователя: виден всегда,
// подсвечен, пока режим действует; нажатие явно переключает «Вкл» ↔ «Выкл», правая кнопка открывает
// вкладку.

import {SettingsSection} from '@app/features/app/components/dialogs/shared/SettingsSection';
import {SettingsTabContainer} from '@app/features/app/components/dialogs/shared/SettingsTabLayout';
import {UserSettingsModal} from '@app/features/app/components/dialogs/LoadableSettingsModals';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import FocusRing from '@app/features/ui/focus_ring/FocusRing';
import {RadioGroup, type RadioOption} from '@app/features/ui/radio_group/RadioGroup';
import {Tooltip} from '@app/features/ui/tooltip/Tooltip';
import PassiveMode, {type TrafficChoice} from '@app/kitsulan/gateway/PassiveMode';
import styles from '@app/kitsulan/traffic/TrafficSaver.module.css';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {LeafIcon} from '@phosphor-icons/react';
import {clsx} from 'clsx';
import {observer} from 'mobx-react-lite';
import type React from 'react';

export const DATA_SAVER = msg({
	message: 'Data saver',
	comment:
		'Name of the data saver mode (KitsuLAN): the client uses as little network traffic as possible. Settings tab label and section title.',
});
const DESCRIPTION = msg({
	message:
		'Uses as little traffic as possible: channels you are not looking at only show that there is something new, and the rest loads when you ask for it.',
	comment: 'Description of the data saver mode (KitsuLAN) in its settings tab.',
});
const AUTO = msg({message: 'Automatic', comment: 'Data saver option (KitsuLAN): decided by the device.'});
const AUTO_DESCRIPTION = msg({
	message: 'On when the browser asks to save data.',
	comment:
		'Description of the automatic data saver option (KitsuLAN): the browser setting that asks sites to use less data (Chromium "Save-Data").',
});
const ON = msg({message: 'On', comment: 'Data saver option (KitsuLAN): always on.'});
const OFF = msg({message: 'Off', comment: 'Data saver option (KitsuLAN): always off.'});
const NOW_ON = msg({message: 'Data saver is on.', comment: 'Current state of the data saver mode (KitsuLAN).'});
const NOW_ON_AUTO = msg({
	message: 'Data saver is on: the browser asks to save data.',
	comment: 'Current state of the data saver mode (KitsuLAN) when it is automatic and the browser asks to save data.',
});
const NOW_OFF_AUTO = msg({
	message: 'Data saver is off: the browser does not ask to save data.',
	comment: 'Current state of the data saver mode (KitsuLAN) when it is automatic and nothing asks to save data.',
});
const NOW_OFF = msg({message: 'Data saver is off.', comment: 'Current state of the data saver mode (KitsuLAN).'});
const WHAT_CHANGES = msg({
	message: 'What changes',
	comment: 'Section title in the data saver settings tab (KitsuLAN): the list of what the mode changes.',
});
const CHANNEL_HEADS = msg({
	message:
		'Messages in channels you are not looking at do not arrive one by one: the channel only shows that there is something new, and opening it catches up.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list.',
});
const STILL_FULL = msg({
	message:
		'Direct messages, mentions of you and channels set to notify about all messages still arrive in full, with notifications.',
	comment: 'What the data saver mode keeps (KitsuLAN), item of a list.',
});
const TYPING_ONLY_OPEN = msg({
	message: 'Who is typing shows only in open channels.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list.',
});
const MEDIA_ON_REQUEST = msg({
	message: 'Images, videos, GIFs and link previews show a placeholder with the file size and load when you press Load.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list. "Load" is the button on the placeholder.',
});
const TEXT_ON_REQUEST = msg({
	message: 'Text file previews load when you press Show preview.',
	comment:
		'What the data saver mode changes (KitsuLAN), item of a list. "Show preview" is the button on a text file attachment.',
});
const STILL_IMAGES = msg({
	message: 'Animated avatars, emoji and stickers stay still.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list.',
});
const NO_HOVER_PRELOAD = msg({
	message: 'Hovering over channels, profiles and images loads nothing in advance.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list.',
});
const NO_OWN_SIGNALS = msg({
	message: 'Others do not see when you are typing, and your status does not switch to Idle by itself.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list. "Idle" is the away status.',
});
const USAGE_BATCHED = msg({
	message:
		'Which channels, emoji, stickers and memes you use most is saved to your account every 10 minutes instead of right away.',
	comment:
		'What the data saver mode changes (KitsuLAN), item of a list: usage statistics for suggestions are sent in batches.',
});
const INSTANCE_ON_RECONNECT = msg({
	message: 'Instance information is checked after reconnecting instead of every 5 minutes.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list.',
});
const HOME_BY_BUTTON = msg({
	message: 'Community cards on the home page update when you press Refresh.',
	comment:
		'What the data saver mode changes (KitsuLAN), item of a list. "Refresh" is the button on the instance home page.',
});
const UPDATE_BANNER = msg({
	message:
		'A new version of the app shows a banner and does not reload the page by itself, unless the update is urgent.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list.',
});
const CAMERAS_ON_REQUEST = msg({
	message: 'In calls, other people’s cameras show when you press Show camera, in the quality that fits the tile.',
	comment:
		'What the data saver mode changes (KitsuLAN), item of a list. "Show camera" is the button on the tile of a call participant.',
});
const OWN_CAMERA = msg({
	message: 'In calls, your camera sends at most 640×360 at 20 frames per second.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list.',
});
const MICROPHONE_BITRATE = msg({
	message: 'In calls, your microphone sends at most 24 kbps.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list. kbps is kilobits per second.',
});
const NO_VOICE_BACKUP = msg({
	message: 'From the next time you join a call, voices come without the backup copy that covers packet loss.',
	comment: 'What the data saver mode changes (KitsuLAN), item of a list: audio redundancy (RED) is off.',
});
const BUTTON_ON = msg({
	message: 'Data saver is on. Click to turn it off.',
	comment: 'Tooltip of the data saver button next to the user settings button (KitsuLAN).',
});
const BUTTON_ON_AUTO = msg({
	message: 'Data saver is on: the browser asks to save data. Click to turn it off.',
	comment:
		'Tooltip of the data saver button next to the user settings button (KitsuLAN) when the mode is automatic and on.',
});
const BUTTON_OFF = msg({
	message: 'Data saver is off. Click to turn it on.',
	comment: 'Tooltip of the data saver button next to the user settings button (KitsuLAN).',
});

function stateText(i18n: I18n): string {
	const auto = PassiveMode.choice === 'auto';
	if (PassiveMode.on) return i18n._(auto ? NOW_ON_AUTO : NOW_ON);
	return i18n._(auto ? NOW_OFF_AUTO : NOW_OFF);
}

function buttonText(i18n: I18n): string {
	if (!PassiveMode.on) return i18n._(BUTTON_OFF);
	return i18n._(PassiveMode.choice === 'auto' ? BUTTON_ON_AUTO : BUTTON_ON);
}

function openTab(): void {
	ModalCommands.push(
		modal(
			() => <UserSettingsModal initialTab="kitsulan_traffic" data-flx="kitsulan.traffic.settings-modal" />,
			'user-settings',
		),
	);
}

const TrafficSaverTab = observer(function TrafficSaverTab() {
	const {i18n} = useLingui();
	const options: ReadonlyArray<RadioOption<TrafficChoice>> = [
		{value: 'auto', name: i18n._(AUTO), desc: i18n._(AUTO_DESCRIPTION)},
		{value: 'on', name: i18n._(ON)},
		{value: 'off', name: i18n._(OFF)},
	];
	return (
		<SettingsTabContainer data-flx="kitsulan.traffic.tab">
			<SettingsSection
				id="kitsulan-traffic-mode"
				title={i18n._(DATA_SAVER)}
				description={i18n._(DESCRIPTION)}
				data-flx="kitsulan.traffic.mode-section"
			>
				<RadioGroup
					options={options}
					value={PassiveMode.choice}
					onChange={PassiveMode.choose}
					aria-label={i18n._(DATA_SAVER)}
					data-flx="kitsulan.traffic.mode"
				/>
				<p className={styles.state} data-flx="kitsulan.traffic.state">
					{stateText(i18n)}
				</p>
			</SettingsSection>
			<SettingsSection id="kitsulan-traffic-changes" title={i18n._(WHAT_CHANGES)} data-flx="kitsulan.traffic.changes">
				<ul className={styles.list} data-flx="kitsulan.traffic.changes-list">
					<li data-flx="kitsulan.traffic.change">{i18n._(CHANNEL_HEADS)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(STILL_FULL)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(TYPING_ONLY_OPEN)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(MEDIA_ON_REQUEST)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(TEXT_ON_REQUEST)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(STILL_IMAGES)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(NO_HOVER_PRELOAD)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(NO_OWN_SIGNALS)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(USAGE_BATCHED)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(INSTANCE_ON_RECONNECT)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(HOME_BY_BUTTON)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(UPDATE_BANNER)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(CAMERAS_ON_REQUEST)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(OWN_CAMERA)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(MICROPHONE_BITRATE)}</li>
					<li data-flx="kitsulan.traffic.change">{i18n._(NO_VOICE_BACKUP)}</li>
				</ul>
			</SettingsSection>
		</SettingsTabContainer>
	);
});

export default TrafficSaverTab;

interface TrafficSaverButtonProps {
	readonly buttonClass: string;
	readonly iconClass: string;
}

export const TrafficSaverButton = observer(({buttonClass, iconClass}: TrafficSaverButtonProps) => {
	const {i18n} = useLingui();
	const label = buttonText(i18n);
	const onContextMenu = (event: React.MouseEvent) => {
		event.preventDefault();
		event.stopPropagation();
		openTab();
	};
	return (
		<Tooltip text={label} data-flx="kitsulan.traffic.tooltip">
			<FocusRing offset={-2} data-flx="kitsulan.traffic.focus-ring">
				<button
					type="button"
					className={buttonClass}
					aria-label={label}
					aria-pressed={PassiveMode.on}
					onClick={PassiveMode.toggle}
					onContextMenu={onContextMenu}
					data-flx="kitsulan.traffic.button"
				>
					<LeafIcon
						className={clsx(iconClass, PassiveMode.on && styles.on)}
						weight={PassiveMode.on ? 'fill' : 'regular'}
					/>
				</button>
			</FocusRing>
		</Tooltip>
	);
});
