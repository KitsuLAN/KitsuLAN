// SPDX-License-Identifier: AGPL-3.0-or-later
import {Code, ConnectError} from '@connectrpc/connect';
import {performAuthentication} from '@app/features/auth/utils/WebAuthnUtils';
import {requestOptions, assertion} from '@app/kitsulan/rest/PasskeyRoutes';
import type {PasskeyRequestOptions} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {loginToken} from '@app/kitsulan/auth/Reactivate';
import type {LoginSuccessPayload} from '@app/features/auth/state/AuthFlow';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {getElectronAPI, openExternalUrl} from '@app/features/ui/utils/NativeUtils';
import {ssoProviders} from '@app/kitsulan/instance/InstanceSso';
import {clientInfo, deviceName, userPartial} from '@app/kitsulan/rest/Convert';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {useEffect, useMemo, useRef, useState} from 'react';
import {mailText as t} from './Email';
import styles from './Email.module.css';

interface Props {
	base: string;
	onSuccess: (payload: LoginSuccessPayload) => Promise<void>;
	onBack: () => void;
}

export function SsoLogin({base, onSuccess, onBack}: Props) {
	const api = useMemo(
		() =>
			createKitsulanApi(
				base,
				() => null,
				(url, opts) => fetch(url, {...opts, redirect: 'error', credentials: 'omit', referrerPolicy: 'no-referrer'}),
			).identity,
		[base],
	);
	const [flow, setFlow] = useState<{secret: string; name: string} | null>(null);
	const [step, setStep] = useState<'code' | 'email' | 'totp'>('code');
	const [code, setCode] = useState('');
	const [extra, setExtra] = useState('');
	const [options, setOptions] = useState<PasskeyRequestOptions>();
	const [totp, setTotp] = useState(false);
	const [busy, setBusy] = useState(false);
	const [error, setError] = useState(false);
	const pending = useRef<AbortController | null>(null);
	useEffect(() => () => pending.current?.abort(), []);
	const start = async (id: string, name: string) => {
		setBusy(true);
		setError(false);
		const controller = (pending.current = new AbortController());
		const native = getElectronAPI();
		const popup = native ? null : window.open('about:blank', '_blank');
		if (popup) popup.opener = null;
		try {
			if (!native && !popup) throw new Error('Popup blocked');
			const result = await api.beginSsoLogin({providerId: id}, {signal: controller.signal});
			const url = new URL(result.authorizeUrl);
			if (
				url.protocol !== 'https:' ||
				url.username ||
				url.password ||
				url.pathname !== '/connections/oauth/start' ||
				!result.secret
			)
				throw new Error('Invalid SSO start');
			if (popup) popup.location.replace(url.href);
			else await openExternalUrl(url.href);
			setFlow({secret: result.secret, name});
		} catch {
			popup?.close();
			setError(true);
		} finally {
			setBusy(false);
		}
	};
	const finish = async (useKey = false) => {
		if (!flow || busy) return;
		setBusy(true);
		setError(false);
		try {
			const controller = (pending.current = new AbortController());
			let passkey;
			if (useKey && options) {
				const opts = requestOptions(options);
				passkey = assertion(await performAuthentication(opts), opts.challenge);
				if (controller.signal.aborted) return;
			}
			const result = await api.finishSsoLogin(
				{
					secret: flow.secret,
					code: code.trim(),
					emailCode: step === 'email' ? extra.trim() : '',
					totp: step === 'totp' && !useKey ? extra.trim() : '',
					passkey,
					deviceName: deviceName(),
					client: clientInfo(),
				},
				{signal: controller.signal},
			);
			setExtra('');
			if (result.emailCodeRequired) {
				setStep('email');
				return;
			}
			if (result.totpRequired || result.backupAllowed || result.passkeyOptions) {
				setOptions(result.passkeyOptions);
				setTotp(result.totpRequired);
				setStep('totp');
				return;
			}
			if (!result.user) throw new Error('Missing session');
			const user = userPartial(result.user);
			await onSuccess({
				userId: user.id,
				token: await loginToken(api, result.session, controller.signal),
				userData: {
					username: user.username,
					discriminator: user.discriminator,
					globalName: user.global_name,
					avatar: user.avatar,
				},
			});
		} catch (error) {
			if (error instanceof ConnectError && error.code === Code.Canceled) {
				if (!pending.current?.signal.aborted) onBack();
				return;
			}
			setError(true);
		} finally {
			setBusy(false);
		}
	};
	return (
		<form
			className={styles.form}
			onSubmit={(e) => {
				e.preventDefault();
				void finish();
			}}
		>
			<strong>{flow?.name ?? t('Вход через внешний сервис', 'Sign in with a provider')}</strong>
			{!flow ? (
				<>
					<p>
						{t(
							'Выберите сервис, которому вы разрешили вход в настройках безопасности. Откроется браузер.',
							'Choose a provider you enabled in Security. It will open in your browser.',
						)}
					</p>
					{ssoProviders(base).map((p) => (
						<Button type="button" key={p.id} disabled={busy} onClick={() => void start(p.id, p.name)}>
							{p.name}
						</Button>
					))}
				</>
			) : (
				<>
					{step === 'code' && (
						<p>
							{t(
								'После входа в браузере перенесите код сюда в течение 5 минут. Используйте только свой код.',
								'After signing in through your browser, enter your own code here within 5 minutes.',
							)}
						</p>
					)}
					<Input
						key={step}
						autoFocus
						required
						autoComplete="one-time-code"
						label={
							step === 'code'
								? t('Код из браузера', 'Browser code')
								: step === 'email'
									? t('Новый IP. Код из письма', 'New IP. Email code')
									: totp
										? t('Код из приложения или резервный код', 'Authenticator or backup code')
										: t('Резервный код', 'Backup code')
						}
						value={step === 'code' ? code : extra}
						onChange={(e) => (step === 'code' ? setCode : setExtra)(e.target.value)}
					/>
					{step === 'totp' && options && (
						<Button type="button" disabled={busy} onClick={() => void finish(true)}>
							{t('Использовать ключ доступа', 'Use a passkey')}
						</Button>
					)}
					<Button type="submit" submitting={busy}>
						{t('Продолжить', 'Continue')}
					</Button>
				</>
			)}
			{error && (
				<p className={styles.error} role="alert">
					{flow
						? t('Проверьте код или начните вход заново.', 'Check your code or start again.')
						: t('Разрешите всплывающие окна и повторите попытку.', 'Allow pop-ups and try again.')}
				</p>
			)}
			<Button type="button" variant="secondary" onClick={onBack} disabled={busy}>
				{t('Назад', 'Back')}
			</Button>
		</form>
	);
}
