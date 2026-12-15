// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {mailText as t} from '@app/kitsulan/auth/Email';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {IncomingWebhook} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {useEffect, useMemo, useState} from 'react';
import styles from './IncomingWebhooks.module.css';

type Action = 'create' | 'rename' | 'rotate' | 'delete';

// Секрет живёт только в открытой вкладке, список из ядра его не содержит.
export function IncomingWebhooks({channelId}: {channelId: string}) {
	const base = RuntimeConfig.apiEndpoint;
	const api = useMemo(() => createKitsulanApi(base, () => SessionManager.token).guild, [base]);
	const channel = BigInt(channelId);
	const [items, setItems] = useState<IncomingWebhook[]>([]);
	const [action, setAction] = useState<Action>('create');
	const [selected, setSelected] = useState<IncomingWebhook>();
	const [name, setName] = useState('');
	const [suffix, setSuffix] = useState('');
	const [url, setUrl] = useState('');
	const [busy, setBusy] = useState(true);
	const [error, setError] = useState('');
	const [copied, setCopied] = useState(false);
	const titles = {
		create: t('Создать вебхук', 'Create webhook'),
		rename: t('Переименовать', 'Rename'),
		rotate: t('Заменить ссылку', 'Rotate URL'),
		delete: t('Удалить', 'Delete'),
	};
	useEffect(() => {
		const stop = new AbortController();
		void api.listIncomingWebhooks({channelId: channel}, {signal: stop.signal})
			.then((result) => setItems(result.webhooks))
			.catch(() => {if (!stop.signal.aborted) setError(t('Не удалось загрузить вебхуки.', 'Could not load webhooks.'));})
			.finally(() => {if (!stop.signal.aborted) setBusy(false);});
		return () => stop.abort();
	}, [api, channel]);

	function edit(next: Action, item?: IncomingWebhook) {
		setAction(next);
		setSelected(item);
		setName(item?.name ?? '');
		setUrl('');
		setSuffix('');
		setCopied(false);
		setError('');
	}

	async function submit() {
		if (busy) return;
		setBusy(true);
		setError('');
		const request = {channelId: channel, webhookId: selected?.webhookId ?? 0n, name: name.trim()};
		try {
			let token = '';
			if (action === 'create') {
				const result = await api.createIncomingWebhook(request);
				if (!result.webhook) throw new Error();
				setItems([...items, result.webhook]);
				token = result.token;
			} else if (action === 'rotate') {
				token = (await api.rotateIncomingWebhook(request)).token;
			} else if (action === 'rename') {
				await api.renameIncomingWebhook(request);
				setItems(items.map((item) => item === selected ? {...item, name: request.name} : item));
			} else {
				await api.deleteIncomingWebhook(request);
				setItems(items.filter((item) => item !== selected));
			}
			edit('create');
			if (token) setUrl(new URL('/webhooks/' + token, base).href);
		} catch {
			setError(t('Не удалось изменить вебхук. Проверьте имя и права канала.', 'Could not change webhook. Check the name and channel permissions.'));
		} finally {
			setBusy(false);
		}
	}

	const naming = action === 'rename' || action === 'create';
	return (
		<section className={styles.panel}>
			<h3>{t('Входящие вебхуки', 'Incoming webhooks')} · {items.length}/15</h3>
			<p>{t('Для текста и карточек отправляйте JSON с content или embeds. Для файлов используйте multipart с files[0] и payload_json. Для Slack добавьте /slack и используйте text. Для открытой публичной ветки добавьте ?thread_id=ID.',
				'Send JSON with content or embeds. For files, use multipart with files[0] and payload_json. For Slack append /slack and use text. For an open public thread append ?thread_id=ID.')}</p>
			{url ? (
				<>
					<strong>{t('Сохраните ссылку сейчас. Любой, у кого она есть, сможет писать в канал. Повторно посмотреть её нельзя.',
						'Save this URL now. Anyone with it can post in this channel. It will only be shown once.')}</strong>
					<div className={styles.actions} role="group" aria-label={t('Формат', 'Format')}>
						{['JSON', 'Slack', 'GitHub', 'GitLab', 'Forgejo', 'Gitea'].map((name) => {
							const path = name === 'JSON' ? '' : '/' + name.toLowerCase();
							return (
								<Button key={name} small type="button" aria-pressed={suffix === path}
									variant={suffix === path ? 'primary' : 'secondary'}
									onClick={() => {setSuffix(path); setCopied(false);}}>
									{name}
								</Button>
							);
						})}
					</div>
					{suffix && suffix !== '/slack' && <p>{t(
						'Выберите JSON и события push, задач, запросов на слияние или релизов. Формат меняет только адрес. Подпись отправителя не проверяется.',
						'Select JSON and push, issue, pull or merge request, or release events. Format only changes the URL. Sender signatures are not verified.',
					)}</p>}
					<Input label={t('Секретная ссылка', 'Secret URL')} readOnly value={url + suffix} onFocus={(event) => event.target.select()} />
					<div className={styles.actions}>
						<Button small type="button" onClick={async () => {
							try {await navigator.clipboard.writeText(url + suffix); setCopied(true);}
							catch {setError(t('Скопируйте ссылку вручную.', 'Copy the URL manually.'));}
						}}>{copied ? t('Скопировано', 'Copied') : t('Копировать', 'Copy')}</Button>
						<Button small type="button" variant="secondary" onClick={() => edit('create')}>{t('Готово', 'Done')}</Button>
					</div>
				</>
			) : (
				<>
					{selected && <strong>{titles[action]} · {selected.name}</strong>}
					{naming ? (
						<Input label={t('Имя вебхука', 'Webhook name')} maxLength={80} value={name} onChange={(e) => setName(e.target.value)} />
					) : <p>{t('Старая ссылка сразу перестанет работать. Отправленные сообщения останутся.',
						'The old URL will stop working immediately. Existing messages will remain.')}</p>}
					<div className={styles.actions}>
						<Button small type="button" disabled={busy || (naming && !name.trim()) || (action === 'create' && items.length >= 15)}
							onClick={() => void submit()}>{titles[action]}</Button>
						{selected && <Button small type="button" disabled={busy} variant="secondary" onClick={() => edit('create')}>{t('Отмена', 'Cancel')}</Button>}
					</div>
				</>
			)}
			{error && <p role="alert">{error}</p>}
			{items.map((item) => (
				<div className={styles.row} key={String(item.webhookId)}>
					<strong>{item.name}</strong>
					<div className={styles.actions}>
						{(['rename', 'rotate', 'delete'] as const).map((next) => (
							<Button key={next} small variant="secondary" type="button" disabled={busy || !!url} onClick={() => edit(next, item)}>
								{titles[next]}
							</Button>
						))}
					</div>
				</div>
			))}
		</section>
	);
}
