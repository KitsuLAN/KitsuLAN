// SPDX-License-Identifier: AGPL-3.0-or-later

import {SettingsTabSection} from '@app/features/app/components/dialogs/shared/SettingsTabLayout';
import {updateFriendVoiceActivity} from '@app/features/relationship/commands/RelationshipCommands';
import Relationships from '@app/features/relationship/state/Relationships';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {Switch} from '@app/features/ui/components/form/FormSwitch';
import * as UserSettingsCommands from '@app/features/user/commands/UserSettingsCommands';
import {CompactComboboxRow} from '@app/features/user/components/modals/tabs/components/CompactComboboxRow';
import UserSettings from '@app/features/user/state/UserSettings';
import {RelationshipTypes} from '@fluxer/constants/src/UserConstants';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useState} from 'react';

type Choice = 'inherit' | 'show' | 'hide';

export const ActiveNowTabContent: React.FC = observer(() => {
	const {i18n} = useLingui();
	const ru = i18n.locale.startsWith('ru');
	const [saving, setSaving] = useState(false);
	const sharing = UserSettings.defaultShareVoiceActivity;
	const friends = Relationships.getRelationships().filter((rel) => rel.type === RelationshipTypes.FRIEND);
	const save = async (change: () => Promise<void>) => {
		setSaving(true);
		try {
			await change();
		} catch {
			ToastCommands.createToast({
				type: 'error',
				children: ru ? 'Не удалось изменить видимость активности' : 'Could not update voice activity sharing',
			});
		} finally {
			setSaving(false);
		}
	};
	return (
		<SettingsTabSection data-flx="user.privacy-safety-tab.active-now-tab.settings-tab-section">
			<Switch
				label={ru ? 'Показывать друзьям мою голосовую активность' : 'Share my voice activity with friends'}
				description={
					ru
						? 'В профиле и списке друзей видны только доступные для подключения каналы. Личные звонки скрыты. Исключения ниже сохраняются. В самом канале вас по-прежнему видно.'
						: 'Your profile and the friends list show only channels friends can join. Private calls stay hidden. Exceptions below are preserved. You remain visible in the channel itself.'
				}
				value={sharing}
				disabled={saving}
				onChange={(value) => save(() => UserSettingsCommands.update({defaultShareVoiceActivity: value}))}
				data-flx="user.privacy-safety-tab.active-now-tab.switch.share-voice-activity"
			/>
			{friends.map((friend) => (
				<CompactComboboxRow<Choice>
					key={friend.userId}
					label={friend.nickname || friend.user?.username || friend.userId}
					description={friend.nickname ? friend.user?.username : undefined}
					value={friend.shareVoiceActivity === null ? 'inherit' : friend.shareVoiceActivity ? 'show' : 'hide'}
					options={[
						{
							value: 'inherit',
							label: ru
								? sharing
									? 'Как у всех (видно)'
									: 'Как у всех (скрыто)'
								: sharing
									? 'Default (shown)'
									: 'Default (hidden)',
						},
						{value: 'show', label: ru ? 'Показывать' : 'Show'},
						{value: 'hide', label: ru ? 'Скрывать' : 'Hide'},
					]}
					isSearchable={false}
					controlWidth="wide"
					disabled={saving}
					onChange={(value) =>
						save(() => updateFriendVoiceActivity(friend.userId, value === 'inherit' ? null : value === 'show'))
					}
					dataFlx="user.privacy-safety-tab.active-now-tab.friend"
				/>
			))}
		</SettingsTabSection>
	);
});
