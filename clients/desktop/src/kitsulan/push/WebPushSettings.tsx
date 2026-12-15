// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {isDesktopLocalAppDocument} from '@app/features/platform/DesktopLocalAppRuntime';
import {isWebPushBlockedForNativeDesktop} from '@app/features/platform/push/PushSubscriptionService';
import {shouldDisableServiceWorkersForLocalDev} from '@app/features/platform/service_worker/Register';
import {Button} from '@app/features/ui/button/Button';
import {Switch} from '@app/features/ui/components/form/FormSwitch';
import {mailText as t} from '@app/kitsulan/auth/Email';
import styles from '@app/kitsulan/auth/Email.module.css';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {GetWebPushResponse} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {observer} from 'mobx-react-lite';
import {useEffect, useMemo, useState} from 'react';

function same(bytes: ArrayBuffer | null, expected: Uint8Array) {
	return !!bytes && bytes.byteLength === expected.length && new Uint8Array(bytes).every((b, i) => b === expected[i]);
}
async function matches(sub: PushSubscription | null, state: GetWebPushResponse) {
	return (
		!!sub &&
		state.subscribed &&
		same(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(sub.endpoint)), state.endpointDigest)
	);
}
export const WebPushSettings = observer(() => {
	const base = RuntimeConfig.apiEndpoint;
	const token = SessionManager.token;
	const api = useMemo(
		() =>
			createKitsulanApi(
				base,
				() => token,
				(url, opts) => fetch(url, {...opts, redirect: 'error', credentials: 'omit', referrerPolicy: 'no-referrer'}),
			).identity,
		[base, token],
	);
	const [state, setState] = useState<GetWebPushResponse>();
	const [busy, setBusy] = useState(false);
	const [error, setError] = useState('');
	const [stale, setStale] = useState(false);
	const browser = !isWebPushBlockedForNativeDesktop() && !isDesktopLocalAppDocument();
	const supported =
		browser &&
		window.isSecureContext &&
		'Notification' in window &&
		'PushManager' in window &&
		'serviceWorker' in navigator &&
		!shouldDisableServiceWorkersForLocalDev();
	useEffect(() => {
		if (!browser || !token) return;
		const controller = new AbortController();
		const changed = (e: MessageEvent) => {
			if (e.data?.type === 'KITSULAN_PUSH_CHANGED') setStale(true);
		};
		navigator.serviceWorker?.addEventListener('message', changed);
		setState(undefined);
		setError('');
		setStale(false);
		void (async () => {
			const r = await api.getWebPush({}, {signal: controller.signal});
			if (controller.signal.aborted) return;
			setState(r);
			if (r.subscribed && supported) {
				const sw = await navigator.serviceWorker.getRegistration();
				const sub = await sw?.pushManager.getSubscription();
				const current = await matches(sub ?? null, r);
				if (!controller.signal.aborted) setStale(!current || Notification.permission !== 'granted');
			}
		})().catch(() => {
			if (!controller.signal.aborted) setStale(true);
		});
		return () => {
			controller.abort();
			navigator.serviceWorker?.removeEventListener('message', changed);
		};
	}, [api, browser, supported, token]);
	if (!state || (!state.applicationServerKey.length && !state.subscribed)) return null;
	const update = async (enabled: boolean, preview = false) => {
		if (busy) return;
		setBusy(true);
		setError('');
		try {
			if (!enabled) {
				await api.setWebPush({enabled: false});
				const sw = await navigator.serviceWorker?.getRegistration();
				const local = await sw?.pushManager.getSubscription();
				if (local && (await matches(local, state))) await local.unsubscribe();
			} else {
				if (Notification.permission !== 'granted' && (await Notification.requestPermission()) !== 'granted') {
					setError(
						t(
							'Разрешите уведомления для этого сайта в браузере.',
							'Allow notifications for this site in your browser.',
						),
					);
					return;
				}
				const sw = await navigator.serviceWorker.getRegistration();
				if (!sw?.active) throw Error();
				const key = state.applicationServerKey;
				const prior = await sw.pushManager.getSubscription();
				if (prior && !same(prior.options.applicationServerKey, key)) {
					setError(
						t(
							'Этот браузер уже подписан на другой сервер. Отключите прежнюю подписку в его настройках.',
							'This browser is subscribed to a different server. Disable the previous subscription first.',
						),
					);
					return;
				}
				const sub =
					prior ?? (await sw.pushManager.subscribe({userVisibleOnly: true, applicationServerKey: new Uint8Array(key)}));
				try {
					const auth = sub.getKey('auth'),
						p256dh = sub.getKey('p256dh');
					if (!auth || !p256dh || token !== SessionManager.token) throw Error();
					await api.setWebPush({
						enabled: true,
						endpoint: sub.endpoint,
						applicationServerKey: key,
						auth: new Uint8Array(auth),
						p256dh: new Uint8Array(p256dh),
						preview,
					});
				} catch (e) {
					if (!prior) await sub.unsubscribe();
					throw e;
				}
			}
			setState(await api.getWebPush({}));
			setStale(false);
		} catch {
			setError(
				t(
					'Не удалось изменить подписку. Проверьте разрешения браузера и доступность службы.',
					'Could not update the subscription. Check browser permissions and service availability.',
				),
			);
		} finally {
			setBusy(false);
		}
	};
	const available = supported && state.applicationServerKey.length > 0;
	return (
		<section className={styles.form}>
			<strong>Web Push</strong>
			<p>
				{t(
					'Личные сообщения и упоминания, когда вы не в сети. Служба браузера видит время доставки и адрес подписки. Текст скрыт по умолчанию.',
					'Direct messages and mentions while offline. Your browser’s push service sees delivery times and the subscription endpoint. Message previews are off by default.',
				)}
			</p>
			{!available && (
				<p>
					{t(
						'Нужны включённый Web Push на сервере и браузер с поддержкой уведомлений в рабочей HTTPS-сборке.',
						'Requires Web Push on the server and a supported browser running the production client over HTTPS.',
					)}
				</p>
			)}
			<Switch
				label={t('Уведомления в этом браузере', 'Push to this browser')}
				value={state.subscribed}
				disabled={busy || (!available && !state.subscribed)}
				onChange={(v) => void update(v)}
			/>
			{state.subscribed &&
				available &&
				(stale ? (
					<div className={styles.actions}>
						<Button disabled={busy} onClick={() => void update(true)}>
							{t('Обновить подписку', 'Refresh subscription')}
						</Button>
					</div>
				) : (
					<Switch
						label={t('Показывать имя и начало сообщения', 'Show sender and message preview')}
						description={t(
							'Содержимое может быть видно на экране блокировки.',
							'Content may appear on your lock screen.',
						)}
						value={state.preview}
						disabled={busy}
						onChange={(v) => void update(true, v)}
					/>
				))}
			{error && (
				<p role="alert" className={styles.error}>
					{error}
				</p>
			)}
		</section>
	);
});
