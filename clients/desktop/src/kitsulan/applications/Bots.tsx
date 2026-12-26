// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {mailText as t} from '@app/kitsulan/auth/Email';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {
	BotAction,
	type ApplicationBot,
	type DeveloperApplication,
	type GuildBot,
} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {useEffect, useMemo, useState} from 'react';
import styles from './ApplicationsTab.module.css';

function useApi() {
	const base = RuntimeConfig.apiEndpoint;
	return useMemo(() => createKitsulanApi(base, () => SessionManager.token).identity, [base]);
}

const sendLabel = () => t('Отправлять сообщения', 'Send messages');
const liveLabel = () => t('Получать новые сообщения', 'Receive new messages');
const threadLabel = () => t('Отправлять сообщения в публичных ветках', 'Send messages in public threads');
const historyLabel = () => t('Читать историю', 'Read message history');

export function BotControls({
	app,
	reload,
	disabled,
}: {
	app: DeveloperApplication;
	reload: () => void;
	disabled: boolean;
}) {
	const api = useApi();
	const [action, choose] = useState<BotAction>();
	const [send, setSend] = useState(false);
	const [history, setHistory] = useState(false);
	const [threadSend, setThreadSend] = useState(false);
	const [live, setLive] = useState(false);
	const [busy, setBusy] = useState(false);
	const [token, setToken] = useState('');
	const [error, setError] = useState('');
	const [copied, setCopied] = useState(false);
	const labels = {
		[BotAction.REQUEST_PERMISSIONS]: t('Расширить запрос прав', 'Request additional permissions'),
		[BotAction.CREATE]: t('Создать бота', 'Create bot'),
		[BotAction.ROTATE]: app.hasToken ? t('Заменить токен', 'Rotate token') : t('Выпустить токен', 'Issue token'),
		[BotAction.REVOKE]: t('Отозвать токен', 'Revoke token'),
		[BotAction.REQUEST_LIVE]: t('Запросить новые сообщения', 'Request live messages'),
		[BotAction.UNSPECIFIED]: '',
	};
	async function save() {
		if (!action || busy) return;
		setBusy(true);
		setError('');
		try {
			const result = await api.manageApplicationBot({
				applicationId: app.applicationId,
				action,
				requestSend: send,
				requestThreadSend: threadSend,
				requestHistory: history,
				requestLive: live,
			});
			if (result.token) {
				setToken(result.token);
				choose(undefined);
			} else reload();
		} catch {
			setError(t('Не удалось изменить бота. Обновите список.', 'Could not update the bot. Refresh the list.'));
		} finally {
			setBusy(false);
		}
	}
	if (token)
		return (
			<div className={styles.group}>
				<p>
					{t(
						'Сохраните секретный токен сейчас. После закрытия его можно только заменить.',
						'Save the secret token now. Once closed, it can only be replaced.',
					)}
				</p>
				<Input label={t('Токен бота', 'Bot token')} value={token} readOnly onFocus={(e) => e.target.select()} />
				<div className={styles.actions}>
					<Button
						small
						type="button"
						onClick={async () => {
							try {
								await navigator.clipboard.writeText(token);
								setCopied(true);
							} catch {
								setError(t('Скопируйте токен вручную.', 'Copy the token manually.'));
							}
						}}
					>
						{copied ? t('Скопировано', 'Copied') : t('Копировать токен', 'Copy token')}
					</Button>
					<Button
						small
						type="button"
						variant="secondary"
						onClick={() => {
							setToken('');
							reload();
						}}
					>
						{t('Готово', 'Done')}
					</Button>
				</div>
				{error && <p role="alert">{error}</p>}
			</div>
		);
	return (
		<div className={styles.group}>
			{app.bot && (
				<>
					<strong>
						{t('Бот', 'Bot')} · {app.bot.name}
					</strong>
					<p>
						{t(
							'Для установки передайте администратору сообщества ID приложения. Токен оставьте у себя.',
							'Share the application ID with the community manager to install the bot. Keep the token private.',
						)}
					</p>
					<p>
						{t('Запрашивает', 'Requests')} · {t('Просматривать каналы', 'View channels')}
						{app.bot.requestsSend && ' · ' + sendLabel()}
						{app.bot.requestsThreadSend && ' · ' + threadLabel()}
						{app.bot.requestsLive && ' · ' + liveLabel()}
						{app.bot.requestsHistory && ' · ' + historyLabel()}
					</p>
				</>
			)}
			{!action ? (
				<div className={styles.actions}>
					{(app.bot ? (app.hasToken ? [BotAction.ROTATE, BotAction.REVOKE] : [BotAction.ROTATE]) : [BotAction.CREATE])
						.concat(app.bot && !(app.bot.requestsLive && app.bot.requestsThreadSend && app.bot.requestsSend && app.bot.requestsHistory) ? [BotAction.REQUEST_PERMISSIONS] : [])
						.map((a) => (
							<Button
								small
								type="button"
								key={a}
								disabled={disabled || busy}
								variant="secondary"
								onClick={() => {
									setSend(!!app.bot?.requestsSend);
									setHistory(!!app.bot?.requestsHistory);
									setLive(!!app.bot?.requestsLive);
									setThreadSend(!!app.bot?.requestsThreadSend);
									choose(a);
								}}
							>
								{labels[a]}
							</Button>
						))}
				</div>
			) : (
				<>
					{action === BotAction.CREATE || action === BotAction.REQUEST_PERMISSIONS ? (
						<>
							<p>
								{t(
									'Новые запрошенные права роли должен подтвердить администратор сообщества. Токен менять не нужно.',
									'Community managers must approve additional role permissions. The token stays the same.',
								)}
							</p>
							<label><input type="checkbox" checked={send} disabled={app.bot?.requestsSend} onChange={(e) => setSend(e.target.checked)} /> {sendLabel()}</label>
							<label><input type="checkbox" checked={threadSend} disabled={app.bot?.requestsThreadSend} onChange={(e) => setThreadSend(e.target.checked)} /> {threadLabel()}</label>
							<label><input type="checkbox" checked={history} disabled={app.bot?.requestsHistory} onChange={(e) => setHistory(e.target.checked)} /> {historyLabel()}</label>
							<label><input type="checkbox" checked={live} disabled={app.bot?.requestsLive} onChange={(e) => setLive(e.target.checked)} /> {liveLabel()}</label>
						</>
					) : (
						app.hasToken && (
							<p>
								{t(
									'Текущий токен сразу перестанет работать во всех сообществах.',
									'The current token will immediately stop working in every community.',
								)}
							</p>
						)
					)}
					<div className={styles.actions}>
						<Button small type="button" disabled={busy || disabled} onClick={() => void save()}>
							{labels[action]}
						</Button>
						<Button small type="button" disabled={busy} variant="secondary" onClick={() => choose(undefined)}>
							{t('Отмена', 'Cancel')}
						</Button>
					</div>
				</>
			)}
			{error && <p role="alert">{error}</p>}
		</div>
	);
}

export function GuildBots({guildId}: {guildId: string}) {
	return <BotList key={guildId} guildId={BigInt(guildId)} />;
}

function BotList({guildId}: {guildId: bigint}) {
	const api = useApi();
	const [rows, setRows] = useState<GuildBot[]>([]);
	const [id, setId] = useState('');
	const [bot, select] = useState<ApplicationBot>();
	const [send, setSend] = useState(false);
	const [history, setHistory] = useState(false);
	const [threadSend, setThreadSend] = useState(false);
	const [live, setLive] = useState(false);
	const [busy, setBusy] = useState(true);
	const [error, setError] = useState('');
	const [revision, refresh] = useState(0);
	const [removing, setRemoving] = useState(false);
	useEffect(() => {
		let active = true;
		setBusy(true);
		api
			.listGuildBots({guildId})
			.then(
				(r) => {
					if (active) setRows(r.installations);
				},
				() => {
					if (active) setError(t('Не удалось загрузить список ботов.', 'Could not load bots.'));
				},
			)
			.finally(() => {
				if (active) setBusy(false);
			});
		return () => {
			active = false;
		};
	}, [api, guildId, revision]);
	function edit(next?: ApplicationBot, remove = false) {
		const row = rows.find((i) => i.bot?.botId === next?.botId);
		setError('');
		select(next);
		setRemoving(remove);
		setSend(row?.send ?? false);
		setHistory(row?.history ?? false);
		setLive(row?.live ?? false);
		setThreadSend(row?.threadSend ?? false);
	}
	async function preview() {
		setBusy(true);
		setError('');
		try {
			const result = await api.previewGuildBot({guildId, applicationId: BigInt(id)});
			edit(result.bot);
		} catch {
			setError(
				t(
					'Проверьте ID приложения и права управлять сообществом и ролями.',
					'Check the application ID and your Manage Community and Manage Roles permissions.',
				),
			);
		} finally {
			setBusy(false);
		}
	}
	async function save() {
		if (!bot || busy) return;
		setBusy(true);
		try {
			const applicationId = bot.applicationId;
			if (removing) await api.removeGuildBot({guildId, applicationId});
			else await api.installGuildBot({guildId, applicationId, botId: bot.botId, send, history, live, threadSend, useRole: true});
			edit();
			setId('');
			refresh((v) => v + 1);
		} catch {
			setError(
				t(
					'Не удалось изменить установку. Проверьте права и обновите список.',
					'Could not update installation. Check your permissions and refresh.',
				),
			);
			setBusy(false);
		}
	}
	const installed = bot && rows.some((r) => r.bot?.botId === bot.botId);
	const removeLabel = t('Удалить из сообщества', 'Remove from community');
	return (
		<section className={styles.panel}>
			{error && (
				<div role="alert">
					{error}{' '}
					<Button
						small
						type="button"
						onClick={() => {
							edit();
							refresh((v) => v + 1);
						}}
					>
						{t('Обновить', 'Refresh')}
					</Button>
				</div>
			)}
			{!bot ? (
				<>
					<Input
						label={t('ID приложения', 'Application ID')}
						value={id}
						maxLength={19}
						onChange={(e) => setId(e.target.value.trim())}
					/>
					<div>
						<Button
							small
							type="button"
							disabled={busy || !/^\d{1,19}$/.test(id) || BigInt(id) > 9223372036854775807n}
							onClick={() => void preview()}
						>
							{t('Посмотреть запрос', 'Review request')}
						</Button>
					</div>
					{rows.map(
						({bot: b, send: s, history: h, live: l, threadSend: ts, roleId}) =>
							b && (
								<article key={String(b.botId)} className={styles.card}>
									<strong>{b.name}</strong>
									<code>ID {String(b.applicationId)}</code>
									<p>
										{t('Просматривать каналы', 'View channels')}
										{s && ' · ' + sendLabel()}
										{ts && ' · ' + threadLabel()}
										{roleId !== 0n && ' · ' + t('Роль', 'Role') + ' ' + String(roleId)}
										{l && ' · ' + liveLabel()}
										{h && ' · ' + historyLabel()}
									</p>
									<div className={styles.actions}>
										<Button small type="button" disabled={busy} variant="secondary" onClick={() => edit(b)}>
											{t('Разрешения', 'Permissions')}
										</Button>
										<Button small type="button" disabled={busy} variant="secondary" onClick={() => edit(b, true)}>
											{removeLabel}
										</Button>
									</div>
								</article>
							),
					)}
				</>
			) : (
				<article className={styles.card}>
					<strong>{bot.name}</strong>
					<code>ID {String(bot.applicationId)}</code>
					{removing ? (
						<p>{t('Бот потеряет доступ к этому сообществу.', 'This bot will lose access to this community.')}</p>
					) : (
						<>
							<p>
								{t(
									'При сохранении бот получит управляемую роль и права @everyone, включая чтение истории и отправку, если они разрешены. Галочки добавляют права. Запреты задаются в настройках канала для роли бота. Получение новых сообщений сообщества требует отдельного согласия.',
									'Saving grants a managed role and @everyone permissions, including history and sending where allowed. Checkboxes add permissions. Set restrictions for the bot role in channel settings. Receiving live community messages requires separate approval.',
								)}
							</p>
							<p>
								{t(
									'По умолчанию бот сможет писать участникам в ЛС и читать историю своей переписки с ними. Каждый участник может запретить ЛС ботов в настройках приватности сообщества.',
									'By default, the bot can message members and read its own conversations with them. Each member can disable bot DMs in community privacy settings.',
								)}
							</p>
							{bot.requestsSend && (
								<label>
									<input type="checkbox" checked={send} onChange={(e) => setSend(e.target.checked)} /> {sendLabel()}
								</label>
							)}
							{bot.requestsThreadSend && (
								<label>
									<input type="checkbox" checked={threadSend} onChange={(e) => setThreadSend(e.target.checked)} /> {threadLabel()}
								</label>
							)}
							{bot.requestsLive && (
								<label>
									<input type="checkbox" checked={live} onChange={(e) => setLive(e.target.checked)} /> {liveLabel()}
								</label>
							)}
							{bot.requestsHistory && (
								<label>
									<input type="checkbox" checked={history} onChange={(e) => setHistory(e.target.checked)} />{' '}
									{historyLabel()}
								</label>
							)}
						</>
					)}
					<div className={styles.actions}>
						<Button
							small
							type="button"
							disabled={busy}
							variant={removing ? 'danger' : 'primary'}
							onClick={() => void save()}
						>
							{removing
								? removeLabel
								: installed
									? t('Сохранить права', 'Save permissions')
									: t('Установить бота', 'Install bot')}
						</Button>
						<Button small type="button" variant="secondary" disabled={busy} onClick={() => edit()}>
							{t('Отмена', 'Cancel')}
						</Button>
					</div>
				</article>
			)}
		</section>
	);
}
