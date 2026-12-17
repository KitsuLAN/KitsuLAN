// SPDX-License-Identifier: AGPL-3.0-or-later

import {loginToken} from '@app/kitsulan/auth/Reactivate';
import {hasEmail, mailText as t} from './Email';
import type {RuntimeConfigSnapshot} from '@app/features/app/state/InstanceSnapshotStore';
import * as AuthenticationCommands from '@app/features/auth/commands/AuthenticationCommands';
import styles from '@app/features/auth/components/pages/RecoverAccountPage.module.css';
import {AuthRouterLink} from '@app/features/auth/flow/AuthRouterLink';
import {AuthRuntimeTargetGate} from '@app/features/auth/flow/AuthRuntimeTargetGate';
import {useAuthPresentation} from '@app/features/auth/flow/useAuthPresentation';
import type {LoginSuccessPayload} from '@app/features/auth/state/AuthFlow';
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

interface RecoverFormProps {
	runtimeSnapshot: RuntimeConfigSnapshot;
	onRecovered?: (payload: LoginSuccessPayload) => Promise<void>;
	onBack?: () => void;
}

export const RecoverForm = observer(({runtimeSnapshot, onRecovered, onBack}: RecoverFormProps) => {
	const {i18n} = useLingui();
	const [mail, setMail] = useState(false);
	const [sent, setSent] = useState(false);
	const [done, setDone] = useState(false);
	const [totp, setTotp] = useState('');
	const [username, setUsername] = useState('');
	const [code, setCode] = useState('');
	const [password, setPassword] = useState('');
	const [errors, setErrors] = useState<Record<string, string>>({});
	const [busy, setBusy] = useState(false);

	const submit = async () => {
		if (mail) {
			setBusy(true);
			setErrors({});
			try {
				const api = createKitsulanApi(runtimeSnapshot.apiEndpoint).identity;
				const address = username.trim();
				if (!sent) {
					await api.requestEmailReset({address});
					setSent(true);
				} else {
					await api.resetEmailPassword({address, code: code.trim(), newPassword: password, totp});
					setPassword('');
					setTotp('');
					setUsername('');
					setCode('');
					setDone(true);
				}
			} catch {
				setErrors({form: t('Проверьте данные или повторите позже.', 'Check your details or try later.')});
			} finally {
				setBusy(false);
			}
			return;
		}
		const missing = Object.fromEntries(
			Object.entries({username, recovery_code: code, new_password: password})
				.filter(([, value]) => value.trim() === '')
				.map(([field]) => [field, i18n._(REQUIRED)]),
		);
		setErrors(missing);
		if (Object.keys(missing).length > 0) return;
		setBusy(true);
		try {
			const api = createKitsulanApi(runtimeSnapshot.apiEndpoint).identity;
			const response = await api.recoverWithCode({
				username: username.trim(),
				recoveryCode: code.trim(),
				newPassword: password,
				deviceName: deviceName(),
				client: clientInfo(),
			});
			setCode('');
			setPassword('');
			const payload: LoginSuccessPayload = {
				token: await loginToken(api, response.session),
				userId: (response.user?.userId ?? 0n).toString(),
				userData: userPartial(response.user) as never,
			};
			if (onRecovered) await onRecovered(payload);
			else await AuthenticationCommands.completeLogin({...payload, runtimeSnapshot});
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
			<h1 className={styles.title}>{mail ? t('Сброс пароля по почте', 'Reset password by email') : i18n._(TITLE)}</h1>
			<p className={styles.description}>
				{!mail
					? i18n._(DESCRIPTION)
					: done
						? t('Пароль изменён. Войдите заново.', 'Password changed. Sign in again.')
						: sent
							? t(
									'Если восстановление включено, код придёт на почту. Он действует 10 минут.',
									'If email recovery is enabled, a code will arrive. It expires in 10 minutes.',
								)
							: t('Введите подтверждённый адрес.', 'Enter your verified address.')}
			</p>
			{errors.form && (
				<div className={styles.formError} role="alert">
					{errors.form}
				</div>
			)}
			{!done && (
				<form
					className={styles.form}
					noValidate
					onSubmit={(event) => {
						event.preventDefault();
						void submit();
					}}
				>
					<Input
						label={mail ? t('Почта', 'Email') : i18n._(USERNAME)}
						type={mail ? 'email' : 'text'}
						disabled={mail && sent}
						value={username}
						onChange={(event) => setUsername(event.target.value)}
						autoComplete="username"
						autoCapitalize="none"
						spellCheck={false}
						error={errors.username}
					/>
					{(!mail || sent) && (
						<>
							<Input
								label={mail ? t('Код из письма', 'Email code') : i18n._(CODE)}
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
							{mail && (
								<Input
									label={t('Код из приложения, если включён', 'Authenticator code, if enabled')}
									value={totp}
									autoComplete="off"
									onChange={(e) => setTotp(e.target.value)}
								/>
							)}
						</>
					)}
					<Button type="submit" submitting={busy}>
						{mail ? (sent ? t('Сменить пароль', 'Reset password') : t('Получить код', 'Send code')) : i18n._(SUBMIT)}
					</Button>
				</form>
			)}
			{!done && hasEmail(runtimeSnapshot.apiEndpoint) && (
				<button
					className={styles.link}
					type="button"
					disabled={busy}
					onClick={() => {
						setMail(!mail);
						setSent(false);
						setErrors({});
						setUsername('');
						setPassword('');
						setTotp('');
						setCode('');
					}}
				>
					{mail
						? t('Использовать код восстановления', 'Use a recovery code')
						: t('Восстановить по почте', 'Recover by email')}
				</button>
			)}
			<div className={styles.footer}>
				{onBack ? (
					<button type="button" className={styles.link} disabled={busy} onClick={onBack}>
						{i18n._(BACK_TO_SIGN_IN_DESCRIPTOR)}
					</button>
				) : (
					<AuthRouterLink to="/login" className={styles.link}>
						{i18n._(BACK_TO_SIGN_IN_DESCRIPTOR)}
					</AuthRouterLink>
				)}
			</div>
		</>
	);
});

const RecoverWithCodePage = observer(function RecoverWithCodePage() {
	const {i18n} = useLingui();
	useFluxerDocumentTitle(i18n._(TITLE));
	useAuthPresentation({variant: AuthCardVariant.STANDARD});
	return (
		<AuthRuntimeTargetGate>
			{(runtimeSnapshot) => <RecoverForm runtimeSnapshot={runtimeSnapshot} />}
		</AuthRuntimeTargetGate>
	);
});

export default RecoverWithCodePage;
