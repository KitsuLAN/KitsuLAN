// SPDX-License-Identifier: AGPL-3.0-or-later
// Статус-текст (Р293): ядро → Fluxer — в настройках аккаунта и в присутствии.

import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {reactionEmoji} from '@app/kitsulan/gateway/translate/Message';
import type {CustomStatusResponse} from '@fluxer/schema/src/domains/user/UserResponseSchemas';
import type {CustomStatus} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';

/**
 * Статус-текст ядра → вид Fluxer. Эмодзи ядра — строкой, как у реакции: Unicode — `emoji_name`, свой
 * эмодзи `<:name:id>` — `emoji_id`, `emoji_name` и `emoji_animated`. Нет статуса — null: погасший
 * ядро не присылает.
 */
export function fluxerCustomStatus(status: CustomStatus | undefined): CustomStatusResponse | null {
	if (status === undefined) return null;
	const emoji = status.emoji === '' ? null : reactionEmoji(status.emoji);
	return {
		text: status.text || null,
		expires_at: status.expiresAtMs ? isoFromMs(status.expiresAtMs) : null,
		emoji_id: emoji?.id ?? null,
		emoji_name: emoji?.name ?? null,
		emoji_animated: emoji?.animated ?? false,
	};
}
