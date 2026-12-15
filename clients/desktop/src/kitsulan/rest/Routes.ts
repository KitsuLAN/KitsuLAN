// SPDX-License-Identifier: AGPL-3.0-or-later
// Все маршруты моста — явным списком: раздел добавляется сюда, а не регистрируется сам.

import {SAVED_MEDIA_ROUTES} from '@app/kitsulan/rest/SavedMediaRoutes';
import {ENTRANCE_SOUND_ROUTES} from '@app/kitsulan/rest/EntranceSoundRoutes';
import {ACCOUNT_ROUTES} from '@app/kitsulan/rest/AccountRoutes';
import {ATTACHMENT_ROUTES} from '@app/kitsulan/rest/AttachmentRoutes';
import {AUDIT_LOG_ROUTES} from '@app/kitsulan/rest/AuditLogRoutes';
import {AUTH_ROUTES} from '@app/kitsulan/rest/AuthRoutes';
import {CALL_ROUTES} from '@app/kitsulan/rest/CallRoutes';
import {CHANNEL_ROUTES} from '@app/kitsulan/rest/ChannelRoutes';
import {CONNECTION_ROUTES} from '@app/kitsulan/rest/ConnectionRoutes';
import {DIRECT_ROUTES} from '@app/kitsulan/rest/DirectRoutes';
import {EXPRESSION_ROUTES} from '@app/kitsulan/rest/ExpressionRoutes';
import {GUILD_ROUTES} from '@app/kitsulan/rest/GuildRoutes';
import {INVITE_ROUTES} from '@app/kitsulan/rest/InviteRoutes';
import {MESSAGE_ROUTES} from '@app/kitsulan/rest/MessageRoutes';
import {NEWS_ROUTES} from '@app/kitsulan/rest/NewsRoutes';
import {THREAD_ROUTES} from '@app/kitsulan/rest/ThreadRoutes';
import {NOTIFICATION_ROUTES} from '@app/kitsulan/rest/NotificationRoutes';
import {PASSKEY_ROUTES} from '@app/kitsulan/rest/PasskeyRoutes';
import {READ_STATE_ROUTES} from '@app/kitsulan/rest/ReadStateRoutes';
import {RELATIONSHIP_ROUTES} from '@app/kitsulan/rest/RelationshipRoutes';
import {REPORT_ROUTES} from '@app/kitsulan/rest/ReportRoutes';
import type {Route} from '@app/kitsulan/rest/RestBridge';
import {SEARCH_ROUTES} from '@app/kitsulan/rest/SearchRoutes';
import {SETTINGS_ROUTES} from '@app/kitsulan/rest/SettingsRoutes';
import {STAGE_ROUTES} from '@app/kitsulan/rest/StageRoutes';
import {STREAM_ROUTES} from '@app/kitsulan/rest/StreamRoutes';

export const ROUTES: ReadonlyArray<Route> = [
	...AUTH_ROUTES,
	...CONNECTION_ROUTES,
	...ACCOUNT_ROUTES,
	...ENTRANCE_SOUND_ROUTES,
	...SAVED_MEDIA_ROUTES,
	...PASSKEY_ROUTES,
	...MESSAGE_ROUTES,
	...SEARCH_ROUTES,
	...ATTACHMENT_ROUTES,
	...READ_STATE_ROUTES,
	...DIRECT_ROUTES,
	...CALL_ROUTES,
	...STAGE_ROUTES,
	...STREAM_ROUTES,
	...SETTINGS_ROUTES,
	...NOTIFICATION_ROUTES,
	...RELATIONSHIP_ROUTES,
	...GUILD_ROUTES,
	...AUDIT_LOG_ROUTES,
	...EXPRESSION_ROUTES,
	...CHANNEL_ROUTES,
	...NEWS_ROUTES,
	...THREAD_ROUTES,
	...INVITE_ROUTES,
	...REPORT_ROUTES,
];
