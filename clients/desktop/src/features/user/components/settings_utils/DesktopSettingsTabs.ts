// SPDX-License-Identifier: AGPL-3.0-or-later

import {ThemesTab} from '@app/features/theme_settings/ThemesTab';
import {AccessibilityTab} from '@app/features/user/components/modals/tabs/AccessibilityTab';
import AccountSecurityTab from '@app/features/user/components/modals/tabs/AccountSecurityTab';
import AdvancedSettingsTab from '@app/features/user/components/modals/tabs/AdvancedSettingsTab';
import {AppearanceTab} from '@app/features/user/components/modals/tabs/AppearanceTab';
import ChatSettingsTab from '@app/features/user/components/modals/tabs/ChatSettingsTab';
import DesktopSettingsTab from '@app/features/user/components/modals/tabs/DesktopSettingsTab';
import KeybindsTab from '@app/features/user/components/modals/tabs/KeybindsTab';
import LanguageTab from '@app/features/user/components/modals/tabs/LanguageTab';
import {AuthorizedApplicationsTab} from '@app/kitsulan/applications/OAuth';
import {ApplicationsTab} from '@app/kitsulan/applications/ApplicationsTab';
import LinkedAccountsTab from '@app/features/user/components/modals/tabs/LinkedAccountsTab';
import MyProfileTab from '@app/features/user/components/modals/tabs/MyProfileTab';
import NotificationsTab from '@app/features/user/components/modals/tabs/NotificationsTab';
import PrivacySafetyTab from '@app/features/user/components/modals/tabs/PrivacySafetyTab';
import VoiceVideoTab from '@app/features/user/components/modals/tabs/VoiceVideoTab';
import type {UserSettingsTabType} from '@app/features/user/components/settings_utils/SettingsSectionRegistry';
import AdminPanelTab from '@app/kitsulan/server/AdminPanelTab';
import StorageRulesTab from '@app/kitsulan/server/StorageRulesTab';
import TrafficSaverTab from '@app/kitsulan/traffic/TrafficSaver';
import type React from 'react';

const DESKTOP_TAB_COMPONENTS: Partial<Record<UserSettingsTabType, React.ComponentType<Record<string, unknown>>>> = {
	my_profile: MyProfileTab,
	account_security: AccountSecurityTab,
	privacy_safety: PrivacySafetyTab,
	blocked_users: AccountSecurityTab,
	devices: AccountSecurityTab,
	applications: ApplicationsTab,
	authorized_apps: AuthorizedApplicationsTab,
	linked_accounts: LinkedAccountsTab,
	appearance: AppearanceTab,
	themes: ThemesTab,
	accessibility: AccessibilityTab,
	chat_settings: ChatSettingsTab,
	voice_video: VoiceVideoTab,
	keybinds: KeybindsTab,
	notifications: NotificationsTab,
	language: LanguageTab,
	desktop_settings: DesktopSettingsTab,
	advanced_settings: AdvancedSettingsTab,
	// KitsuLAN: «Сервер → Панель администратора» — вход в панель и беда на сервере (Р298).
	kitsulan_admin_panel: AdminPanelTab,
	// KitsuLAN: «Сервер → Хранение» — правила размещения больших файлов (Ш6е, Р249).
	kitsulan_storage: StorageRulesTab,
	// KitsuLAN: «Экономия трафика» (Р367).
	kitsulan_traffic: TrafficSaverTab,
};
export const getSettingsTabComponent = (
	tabType: UserSettingsTabType,
): React.ComponentType<Record<string, unknown>> | null => {
	return DESKTOP_TAB_COMPONENTS[tabType] ?? null;
};
