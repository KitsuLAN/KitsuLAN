// SPDX-License-Identifier: AGPL-3.0-or-later

import i18nGlobal from '@app/app/I18n';
import {Endpoints} from '@app/features/app/constants/Endpoints';
import {http} from '@app/features/platform/transport/RestTransport';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {msg} from '@lingui/core/macro';

export async function update(userId: string, note: string): Promise<boolean> {
	try {
		await http.put(Endpoints.USER_NOTE(userId), {body: {note: note.trim() || null}});
		return true;
	} catch {
		ToastCommands.error(i18nGlobal._(msg`Could not save your note. Please try again.`));
		return false;
	}
}
