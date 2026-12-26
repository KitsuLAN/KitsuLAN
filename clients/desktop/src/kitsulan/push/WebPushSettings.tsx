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
import {type GetWebPushResponse, NotificationPreview as Level} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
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
		setState(undefined);
		if (!token) return;
		const controller = new AbortController();
		const changed = (e: MessageEvent) => {
			if (e.data?.type === 'KITSULAN_PUSH_CHANGED') setStale(true);
		};
		navigator.serviceWorker?.addEventListener('message', changed);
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
	if (!state) return null;
	const changeLevel = async (level: Level) => {
		if (busy || !token) return;
		setBusy(true);
		setError('');
		try {
			await api.setNotificationPrivacy({level});
			const updated = await api.getWebPush({});
			if (token === SessionManager.token) setState(updated);
		} catch {
			setError(t('Не удалось изменить уровень уведомлений.', 'Could not change notification privacy.'));
		} finally {
			setBusy(false);
		}
	};
	const update = async (enabled: boolean) => {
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
						level: state.level,
						preview: state.level === Level.TEXT,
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
			<strong>{t('Содержимое уведомлений на этом устройстве', 'Notification content on this device')}</strong>
			{([
				[Level.HIDDEN, t('Только факт сообщения', 'New message only')],
				[Level.SENDER, t('Имя отправителя', 'Sender name')],
				[Level.TEXT, t('Имя и текст', 'Sender and text')],
			] as const).map(([level, label]) => (
				<label key={level} className={styles.option}>
					<input type="radio" name="notification-preview" checked={state.level === level}
						disabled={busy} onChange={() => void changeLevel(level)} />
					{label}
				</label>
			))}
			<p>{t(
				'Для сообщений NSFW текст и медиа скрыты всегда. Чтобы полностью скрыть уведомления на экране блокировки, отключите их в системных настройках уведомлений для браузера или приложения.',
				'NSFW messages never show text or media. To hide notifications on the lock screen, turn them off for your browser or app in system notification settings.',
			)}</p>
			{browser && (state.applicationServerKey.length > 0 || state.subscribed) && (
				<>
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
					{state.subscribed && available && stale && (
						<div className={styles.actions}>
							<Button disabled={busy} onClick={() => void update(true)}>
								{t('Обновить подписку', 'Refresh subscription')}
							</Button>
						</div>
					)}
				</>
			)}
			{error && (
				<p role="alert" className={styles.error}>
					{error}
				</p>
			)}
		</section>
	);
});
