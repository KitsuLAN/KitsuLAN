// SPDX-License-Identifier: AGPL-3.0-or-later

import type {RuntimeConfigSnapshot} from '@app/features/app/state/InstanceSnapshotStore';
import * as AuthenticationCommands from '@app/features/auth/commands/AuthenticationCommands';
import styles from '@app/features/auth/components/pages/RecoverAccountPage.module.css';
import {AuthRouterLink} from '@app/features/auth/flow/AuthRouterLink';
import {AuthRuntimeTargetGate} from '@app/features/auth/flow/AuthRuntimeTargetGate';
import {useAuthPresentation} from '@app/features/auth/flow/useAuthPresentation';
import {AuthCardVariant} from '@app/features/auth/state/AuthLayoutContext';
import {BACK_TO_SIGN_IN_DESCRIPTOR} from '@app/features/i18n/utils/CommonMessageDescriptors';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {useFluxerDocumentTitle} from '@app/features/window/hooks/useFluxerDocumentTitle';
import {clientInfo, deviceName, userPartial} from '@app/kitsulan/rest/Convert';
import {createKitsulanApi, kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {Code, ConnectError} from '@connectrpc/connect';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useState} from 'react';
import {connectErrorText, fieldText} from '@app/kitsulan/ErrorTexts';

/**
 * Вход по коду восстановления (Р12, Р31): имя пользователя, одноразовый код из выданных при регистрации и
 * новый пароль → `RecoverWithCode`. Остальные сессии ядро закрывает само. Заменяет «Забыли
 * пароль?» Fluxer (письмо) и его страницу «набора восстановления» (один ключ, заменяемый при
 * использовании) — у KitsuLAN десять одноразовых кодов.
 */

const TITLE = msg`Sign in with a recovery code`;
const DESCRIPTION = msg`Use one of the recovery codes you saved when you signed up, and choose a new password. Each code works once. Lost all of them? Ask your instance administrator.`;
const USERNAME = msg`Username`;
const CODE = msg`Recovery code`;
const NEW_PASSWORD = msg`New password`;
const SUBMIT = msg`Sign in`;
const REQUIRED = msg`Fill this in`;
const WRONG_CODE = msg`Wrong username or recovery code`;

const RecoverForm = observer(({runtimeSnapshot}: {runtimeSnapshot: RuntimeConfigSnapshot}) => {
	const {i18n} = useLingui();
	const [username, setUsername] = useState('');
	const [code, setCode] = useState('');
	const [password, setPassword] = useState('');
	const [errors, setErrors] = useState<Record<string, string>>({});
	const [busy, setBusy] = useState(false);

	const submit = async () => {
		const missing = Object.fromEntries(
			Object.entries({username, recovery_code: code, new_password: password})
				.filter(([, value]) => value.trim() === '')
				.map(([field]) => [field, i18n._(REQUIRED)]),
		);
		setErrors(missing);
		if (Object.keys(missing).length > 0) return;
		setBusy(true);
		try {
			const response = await createKitsulanApi(runtimeSnapshot.apiEndpoint).identity.recoverWithCode({
				username: username.trim(),
				recoveryCode: code.trim(),
				newPassword: password,
				deviceName: deviceName(),
				client: clientInfo(),
			});
			await AuthenticationCommands.completeLogin({
				token: response.session?.token ?? '',
				userId: (response.user?.userId ?? 0n).toString(),
				userData: userPartial(response.user) as never,
				runtimeSnapshot,
			});
		} catch (error) {
			// Ядро не уточняет, что именно не так (имя или код), — и мы не уточняем.
			if (error instanceof ConnectError && error.code === Code.Unauthenticated) {
				setErrors({form: i18n._(WRONG_CODE)});
				return;
			}
			const detail = kitsulanError(error);
			const byField: Record<string, string> = {};
			for (const violation of detail?.fieldViolations ?? []) byField[violation.field] = fieldText(violation);
			if (Object.keys(byField).length === 0) byField.form = connectErrorText(error);
			setErrors(byField);
		} finally {
			setBusy(false);
		}
	};

	return (
		<>
			<h1 className={styles.title}>{i18n._(TITLE)}</h1>
			<p className={styles.description}>{i18n._(DESCRIPTION)}</p>
			{errors.form && (
				<div className={styles.formError} role="alert">
					{errors.form}
				</div>
			)}
			<form
				className={styles.form}
				noValidate
				onSubmit={(event) => {
					event.preventDefault();
					void submit();
				}}
			>
				<Input
					label={i18n._(USERNAME)}
					value={username}
					onChange={(event) => setUsername(event.target.value)}
					autoComplete="username"
					autoCapitalize="none"
					spellCheck={false}
					error={errors.username}
				/>
				<Input
					label={i18n._(CODE)}
					value={code}
					onChange={(event) => setCode(event.target.value)}
					autoComplete="one-time-code"
					autoCapitalize="characters"
					spellCheck={false}
					error={errors.recovery_code}
				/>
				<Input
					label={i18n._(NEW_PASSWORD)}
					type="password"
					value={password}
					onChange={(event) => setPassword(event.target.value)}
					autoComplete="new-password"
					error={errors.new_password}
				/>
				<Button type="submit" submitting={busy}>
					{i18n._(SUBMIT)}
				</Button>
			</form>
			<div className={styles.footer}>
				<AuthRouterLink to="/login" className={styles.link}>
					{i18n._(BACK_TO_SIGN_IN_DESCRIPTOR)}
				</AuthRouterLink>
			</div>
		</>
	);
});

const RecoverWithCodePage = observer(function RecoverWithCodePage() {
	const {i18n} = useLingui();
	useFluxerDocumentTitle(i18n._(TITLE));
	useAuthPresentation({variant: AuthCardVariant.STANDARD});
	return (
		<AuthRuntimeTargetGate>{(runtimeSnapshot) => <RecoverForm runtimeSnapshot={runtimeSnapshot} />}</AuthRuntimeTargetGate>
	);
});

export default RecoverWithCodePage;
