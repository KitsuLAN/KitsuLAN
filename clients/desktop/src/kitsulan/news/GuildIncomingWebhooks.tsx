// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import Channels from '@app/features/channel/state/Channels';
import Permission from '@app/features/permissions/state/Permission';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {Spinner} from '@app/features/ui/components/Spinner';
import {mailText as t} from '@app/kitsulan/auth/Email';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {Permissions} from '@fluxer/constants/src/ChannelConstants';
import type {IncomingWebhook} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {observer} from 'mobx-react-lite';
import {useEffect, useMemo, useState} from 'react';
import {IncomingWebhooks} from './IncomingWebhooks';
import styles from './IncomingWebhooks.module.css';

function useGuildHooks(guildId: string, active: boolean) {
	const base = RuntimeConfig.apiEndpoint;
	const [hooks, setHooks] = useState<IncomingWebhook[]>();
	const [failed, setFailed] = useState(false);
	const [revision, setRevision] = useState(0);
	useEffect(() => {
		setHooks(undefined);
		setFailed(false);
		if (!active) return;
		const stop = new AbortController();
		const api = createKitsulanApi(base, () => SessionManager.token);
		void api.guild.listIncomingWebhooks({guildId: BigInt(guildId)}, {signal: stop.signal})
			.then(({webhooks}) => {
				if (!stop.signal.aborted) setHooks(webhooks);
			})
			.catch(() => {
				if (!stop.signal.aborted) setFailed(true);
			});
		return () => stop.abort();
	}, [active, base, guildId, revision]);
	return {hooks, failed, reload: () => setRevision((value) => value + 1)};
}

const GuildHookList = observer(({guildId}: {guildId: string}) => {
	const [channelId, setChannelId] = useState<string>();
	const [query, setQuery] = useState('');
	const canManage = Permission.can(Permissions.MANAGE_WEBHOOKS, {guildId});
	const {hooks, failed, reload} = useGuildHooks(guildId, canManage && !channelId);
	const byChannel = useMemo(() => {
		const grouped = new Map<string, string[]>();
		for (const hook of hooks ?? []) {
			const key = String(hook.channelId);
			const names = grouped.get(key) ?? [];
			names.push(hook.name);
			grouped.set(key, names);
		}
		return grouped;
	}, [hooks]);
	if (!canManage) return null;
	const canEdit = (id: string) =>
		Permission.can(Permissions.VIEW_CHANNEL, {guildId, channelId: id}) &&
		Permission.can(Permissions.MANAGE_WEBHOOKS, {guildId, channelId: id});
	if (channelId) {
		const channel = Channels.getChannel(channelId);
		return (
			<section className={styles.panel}>
				<div className={styles.actions}>
					<Button small variant="secondary" type="button" onClick={() => setChannelId(undefined)}>
						{t('Все вебхуки', 'All webhooks')}
					</Button>
					{channel && canEdit(channelId) && <strong>#{channel.name}</strong>}
				</div>
				{channel && canEdit(channelId) ? <IncomingWebhooks key={channelId} channelId={channelId} /> :
					<p>{t('Канал недоступен.', 'Channel unavailable.')}</p>}
			</section>
		);
	}
	const needle = query.trim().replace(/^#/, '').toLowerCase();
	const groups = Channels.getGuildChannels(guildId)
		.filter((channel) => byChannel.has(channel.id) && canEdit(channel.id))
		.map(({id, name}) => {
			const names = byChannel.get(id) ?? [];
			const matches = name?.toLowerCase().includes(needle) ? names : names.filter((v) => v.toLowerCase().includes(needle));
			return {id, name, matches};
		})
		.filter(({matches}) => matches.length > 0)
		.sort((a, b) => (a.name ?? '').localeCompare(b.name ?? ''));
	return (
		<section className={styles.panel}>
			<div className={styles.actions}>
				<h3>{t('Входящие вебхуки', 'Incoming webhooks')}</h3>
				<Button small type="button" variant="secondary" onClick={reload} disabled={!hooks && !failed}>
					{t('Обновить', 'Refresh')}
				</Button>
			</div>
			<p>{t('Здесь видны вебхуки каналов, которыми вы можете управлять. Первый вебхук создаётся в настройках канала.',
				'Only webhooks you can manage are shown. Create the first webhook in channel settings.')}</p>
			{failed ? <p role="alert">{t('Не удалось загрузить вебхуки.', 'Could not load webhooks.')}</p> :
				!hooks ? <Spinner /> : (
					<>
						<Input label={t('Имя вебхука или канал', 'Webhook name or channel')} value={query} onChange={(e) => setQuery(e.target.value)} />
						{groups.length === 0 && <p>{t('Вебхуки не найдены.', 'No webhooks found.')}</p>}
						{groups.map(({id, name, matches}) => (
							<div key={id} className={styles.row}>
								<div>
									<strong>#{name}</strong>
									<ul>{matches.map((value, index) => <li key={index}>{value}</li>)}</ul>
								</div>
								<Button small type="button" variant="secondary" onClick={() => setChannelId(id)}>
									{t('Управлять', 'Manage')}
								</Button>
							</div>
						))}
					</>
				)}
		</section>
	);
});

export function GuildIncomingWebhooks({guildId}: {guildId: string}) {
	return <GuildHookList key={guildId} guildId={guildId} />;
}
