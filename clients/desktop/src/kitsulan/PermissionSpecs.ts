// SPDX-License-Identifier: AGPL-3.0-or-later

import type {PermissionSpec} from '@app/features/permissions/utils/PermissionUtils';
import {SUPPORTED_PERMISSIONS} from '@app/kitsulan/gateway/translate/Common';

/**
 * Редакторы ролей и прав канала показывают только права, у которых есть пара у ядра
 * (`translate/Common.ts`): иначе переключатель сохранялся бы в пустоту. Пустой раздел пропадает.
 */
export function supportedSpecs(specs: Array<PermissionSpec>): Array<PermissionSpec> {
	return specs
		.map((spec) => ({
			...spec,
			permissions: spec.permissions.filter((entry) => (entry.flag & SUPPORTED_PERMISSIONS) === entry.flag),
		}))
		.filter((spec) => spec.permissions.length > 0);
}
