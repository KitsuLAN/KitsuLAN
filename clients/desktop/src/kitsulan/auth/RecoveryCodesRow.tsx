// SPDX-License-Identifier: AGPL-3.0-or-later

import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import {http} from '@app/features/platform/transport/RestTransport';
import {HttpError} from '@app/features/platform/types/EndpointError';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {AccountSecurityRow} from '@app/features/user/components/modals/tabs/account_security_tab/AccountSecurityCard';
import Users from '@app/features/user/state/Users';
import {loadAccountSecurity} from '@app/kitsulan/auth/AccountSecurity';
import {openRecoveryCodesModal} from '@app/kitsulan/auth/RecoveryCodesModal';
import * as FormUtils from '@app/lib/forms';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import {msg} from '@lingui/core/macro';
import {Trans, useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useCallback, useEffect, useState} from 'react';

/**
 * Коды восстановления в настройках безопасности (Р12) вместо набора Fluxer: сколько осталось и
 * новый набор. Текущий пароль спрашивает подтверждение Fluxer (sudo), мост зовёт
 * `RegenerateRecoveryCodes` (`rest/AccountRoutes.ts`). Загружая счётчик, строка заодно даёт строке
 * «Пароль» рядом время его смены (`loadAccountSecurity`).
 */

const REGENERATE_PATH = '/users/@me/recovery-codes';

const ERROR = msg({
	message: 'Could not make new recovery codes',
	comment: 'Error title shown when making a new set of account recovery codes fails.',
});
const CONFIRM_TITLE = msg({
	message: 'Make new recovery codes?',
	comment: 'Title of the confirmation shown before replacing the account recovery codes with a new set.',
});
const CONFIRM_DESCRIPTION = msg({
	message: 'Your current codes stop working as soon as the new ones are made.',
	comment: 'Body of the confirmation shown before replacing the account recovery codes with a new set.',
});
const CONFIRM = msg({
	message: 'Make new codes',
	comment: 'Confirm button that replaces the account recovery codes with a new set.',
});

/** Пароль не ввели — отказ подтверждения, а не ошибка: показывать нечего. */
const passwordDeclined = (error: unknown): boolean =>
	error instanceof HttpError &&
	(error.body as {code?: unknown} | null)?.code === APIErrorCodes.SUDO_MODE_REQUIRED;

export const RecoveryCodesRow = observer(() => {
	const {i18n} = useLingui();
	const [left, setLeft] = useState<number | null>(null);
	const [making, setMaking] = useState(false);
	useEffect(() => {
		let cancelled = false;
		loadAccountSecurity()
			.then(({codesLeft}) => {
				if (!cancelled) setLeft(codesLeft);
			})
			.catch(() => {});
		return () => {
			cancelled = true;
		};
	}, []);
	const make = useCallback(async () => {
		setMaking(true);
		try {
			const response = await http.post<{codes: Array<string>}>(REGENERATE_PATH, {body: {}});
			setLeft(response.body.codes.length);
			openRecoveryCodesModal({codes: response.body.codes, username: Users.currentUser?.username});
		} catch (error) {
			if (!passwordDeclined(error)) FormUtils.pushApiErrorModal(i18n, error, i18n._(ERROR));
		} finally {
			setMaking(false);
		}
	}, [i18n]);
	const confirm = useCallback(() => {
		ModalCommands.push(
			modal(() => (
				<ConfirmModal
					title={i18n._(CONFIRM_TITLE)}
					description={i18n._(CONFIRM_DESCRIPTION)}
					primaryText={i18n._(CONFIRM)}
					onPrimary={make}
					data-flx="kitsulan.recovery-codes-row.confirm-modal"
				/>
			)),
		);
	}, [i18n, make]);
	const none = left === 0;
	return (
		<AccountSecurityRow
			label={<Trans>Recovery codes</Trans>}
			description={
				left !== null && !none ? (
					<Trans>Codes left: {left}. Each one lets you back in once if you forget the password.</Trans>
				) : null
			}
			warning={none ? <Trans>No codes left. Make new ones so you can get back in without the password.</Trans> : null}
			data-flx="kitsulan.recovery-codes-row"
		>
			<Button
				small={true}
				variant={none ? 'primary' : 'secondary'}
				submitting={making}
				onClick={none ? make : confirm}
				data-flx="kitsulan.recovery-codes-row.button.make"
			>
				<Trans>Make new codes</Trans>
			</Button>
		</AccountSecurityRow>
	);
});
