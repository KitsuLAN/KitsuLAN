// SPDX-License-Identifier: AGPL-3.0-or-later

import Permission from '@app/features/permissions/state/Permission';
import {reaction} from 'mobx';
import {useEffect} from 'react';

// Сброс убирает содержимое сразу и отменяет применение ответов со старыми правами.
export function useInboxHistoryAccess(reset: () => void, active = true): void {
	useEffect(() => {
		if (!active) return;
		return reaction(() => Permission.historyAccessKey, reset);
	}, [active, reset]);
}
