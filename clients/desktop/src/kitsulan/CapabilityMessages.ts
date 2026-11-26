// SPDX-License-Identifier: AGPL-3.0-or-later
// Почему спрятанное недоступно — для окон Fluxer, куда к нему всё же можно прийти.

import {msg} from '@lingui/core/macro';

export const ATTACHMENTS_NOT_YET_DESCRIPTOR = msg({
	message: "Sending files isn't available yet.",
	comment: 'Description in the modal shown when files are dropped or pasted while file uploads are not available yet.',
});
