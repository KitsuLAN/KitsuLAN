// SPDX-License-Identifier: AGPL-3.0-or-later
import {mailText as t} from '@app/kitsulan/auth/Email';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {useEffect, useState} from 'react';
import styles from './PrivacyNotice.module.css';

function description(profile: string | null) {
	switch (profile) {
		case 'development':
			return {
				title: t('Разработка · Angie записывает IP', 'Development · Angie logs IP addresses'),
				level: t('информация, предупреждения и ошибки', 'info, warnings and errors'),
			};
		case 'standard':
			return {
				title: t('Обычный · журнал доступа без IP', 'Standard · access log without IP addresses'),
				level: t('предупреждения и ошибки', 'warnings and errors'),
			};
		case 'strict':
			return {
				title: t('Строгий · журнал доступа выключен', 'Strict · access log disabled'),
				level: t('ошибки', 'errors'),
			};
		default:
			return {
				title: profile === null ? t('Проверяем настройки журналов…', 'Checking logging settings…') :
					t('Неизвестно, записывает ли сервер IP', 'IP logging policy unknown'),
				level: null,
			};
	}
}

export function PrivacyNotice({base}: {base: string}) {
	const [result, setResult] = useState<{base: string; profile: string} | null>(null);
	useEffect(() => {
		const controller = new AbortController();
		const save = (profile: string) => {
			if (!controller.signal.aborted) setResult({base, profile});
		};
		createKitsulanApi(base).instance.getInstanceInfo({}, {signal: controller.signal, timeoutMs: 8000})
			.then((info) => save(info.privacyProfile), () => save(''));
		return () => controller.abort();
	}, [base]);
	const profile = result?.base === base ? result.profile : null;
	return <PrivacySummary profile={profile} />;
}

export function PrivacySummary({profile}: {profile: string | null}) {
	const {title, level} = description(profile);
	return (
		<details className={styles.notice} data-flx="kitsulan.instance.privacy">
			<summary aria-live="polite">{t('Приватность', 'Privacy')} · {title}</summary>
			{level && (
				<p>
					{profile === 'strict' ? t('Встроенный Angie не ведёт журнал доступа.', 'The built-in Angie access log is off.') :
						t('Встроенный Angie записывает время, метод, протокол, статус, объём ответа, длительность и параметры TLS. Путь, заголовки и тело запроса в этот журнал не попадают.',
							'The built-in Angie logs time, method, protocol, status, response size, duration and TLS details. This access log excludes paths, headers and request bodies.')}
					{' '}{t('Журнал LiveKit', 'LiveKit logging')} — {level}.
				</p>
			)}
			<p>{t('Настройки сообщает сам сервер. IP обрабатывается при подключении. Внешний прокси, хостер и другие службы могут вести собственные журналы.',
				'These settings are reported by the server. Your IP is processed when connecting. External proxies, the host and other services may keep their own logs.')}</p>
		</details>
	);
}
