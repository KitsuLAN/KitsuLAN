// SPDX-License-Identifier: AGPL-3.0-or-later
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import {mailText as t} from '@app/kitsulan/auth/Email';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {
	DeveloperApplication,
	ListDeveloperApplicationsResponse,
} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {useEffect, useMemo, useRef, useState} from 'react';
import {OAuthControls} from './OAuth';
import {BotControls} from './Bots';
import styles from './ApplicationsTab.module.css';

type Editor = {action: 'create'} | {action: 'rename' | 'delete'; app: DeveloperApplication};

export function ApplicationsTab() {
	const base = RuntimeConfig.apiEndpoint;
	const api = useMemo(() => createKitsulanApi(base, () => SessionManager.token).identity, [base]);
	const [data, setData] = useState<ListDeveloperApplicationsResponse>();
	const [revision, setRevision] = useState(0);
	const [editor, setEditor] = useState<Editor>();
	const [name, setName] = useState('');
	const [busy, setBusy] = useState(true);
	const [error, setError] = useState('');
	const [copied, setCopied] = useState<bigint>();
	const form = useRef<HTMLFormElement>(null);

	useEffect(() => {
		if (editor) form.current?.scrollIntoView({block: 'nearest'});
	}, [editor]);

	useEffect(() => {
		let active = true;
		setBusy(true);
		setData(undefined);
		setError('');
		api
			.listDeveloperApplications({})
			.then(
				(result) => {
					if (active) setData(result);
				},
				() => {
					if (active) setError(t('Не удалось загрузить приложения.', 'Could not load applications.'));
				},
			)
			.finally(() => {
				if (active) setBusy(false);
			});
		return () => {
			active = false;
		};
	}, [api, revision]);

	function edit(next?: Editor) {
		setEditor(next);
		setError('');
		setName(next?.action === 'rename' ? next.app.name : '');
	}

	function reload() {
		edit();
		setRevision((value) => value + 1);
	}

	async function submit() {
		if (!editor || busy) return;
		setBusy(true);
		try {
			if (editor.action === 'create') await api.createDeveloperApplication({name: name.trim()});
			else if (editor.action === 'rename') {
				await api.renameDeveloperApplication({applicationId: editor.app.applicationId, name: name.trim()});
			} else await api.deleteDeveloperApplication({applicationId: editor.app.applicationId});
			reload();
		} catch {
			setBusy(false);
			setError(
				t(
					'Не удалось сохранить изменения. Обновите список и попробуйте снова.',
					'Could not save changes. Refresh the list and try again.',
				),
			);
		}
	}

	const titles = {
		create: t('Создать приложение', 'Create application'),
		rename: t('Переименовать', 'Rename'),
		delete: t('Удалить', 'Delete'),
	};
	return (
		<section className={styles.panel}>
			<h2>
				{t('Мои приложения', 'My applications')}
				{data && ' · ' + data.applications.length + '/' + data.limit}
			</h2>
			<p>
				{t(
					'Регистрация приложения не даёт доступа к сообщениям и сообществам.',
					'Registering an application grants no access to messages or communities.',
				)}
			</p>
			{busy && !data && <p role="status">{t('Загрузка…', 'Loading…')}</p>}
			{error && (
				<div role="alert">
					{error}{' '}
					<Button small type="button" onClick={reload}>
						{t('Обновить', 'Refresh')}
					</Button>
				</div>
			)}
			{data && !data.canCreate && (
				<p>
					{data.applications.length >= data.limit
						? t('Достигнут лимит приложений.', 'Application limit reached.')
						: t(
								'Создавать приложения могут только администраторы инстанса.',
								'Only instance administrators can create applications.',
							)}
				</p>
			)}
			{data?.canCreate && !editor && (
				<div>
					<Button small type="button" onClick={() => edit({action: 'create'})}>
						{titles.create}
					</Button>
				</div>
			)}
			{editor && (
				<form
					ref={form}
					className={styles.card}
					onSubmit={(event) => {
						event.preventDefault();
						void submit();
					}}
				>
					{editor.action === 'delete' ? (
						<div>
							{t('Удалить приложение', 'Delete application')} «{editor.app.name}»?
							{editor.app.bot && (
								<p>
									{t(
										'Бот будет удалён из всех сообществ, токен перестанет работать.',
										'The bot will be removed from every community and its token revoked.',
									)}
								</p>
							)}
						</div>
					) : (
						<Input
							label={t('Название приложения', 'Application name')}
							value={name}
							maxLength={80}
							autoFocus
							disabled={busy}
							onChange={(event) => setName(event.target.value)}
						/>
					)}
					<div className={styles.actions}>
						<Button
							small
							type="submit"
							variant={editor.action === 'delete' ? 'danger' : 'primary'}
							disabled={busy || (editor.action !== 'delete' && !name.trim())}
						>
							{titles[editor.action]}
						</Button>
						<Button small type="button" variant="secondary" disabled={busy} onClick={() => edit()}>
							{t('Отмена', 'Cancel')}
						</Button>
					</div>
				</form>
			)}
			{data?.applications.map((app) => (
				<article key={app.applicationId.toString()} className={styles.card}>
					<strong dir="auto">{app.name}</strong>
					<div className={styles.actions}>
						<code>ID {app.applicationId.toString()}</code>
						<Button
							small
							type="button"
							variant="secondary"
							onClick={async () => {
								try {
									await navigator.clipboard.writeText(app.applicationId.toString());
									setCopied(app.applicationId);
								} catch {
									setError(t('Выделите и скопируйте ID вручную.', 'Select and copy the ID manually.'));
								}
							}}
						>
							{copied === app.applicationId ? t('Скопировано', 'Copied') : t('Копировать ID', 'Copy ID')}
						</Button>
					</div>
					<div className={styles.actions}>
						{(['rename', 'delete'] as const).map((action) => (
							<Button
								key={action}
								small
								type="button"
								variant="secondary"
								disabled={busy || !!editor}
								onClick={() => edit({action, app})}
							>
								{titles[action]}
							</Button>
						))}
					</div>
					<OAuthControls id={app.applicationId} />
					<BotControls app={app} reload={reload} disabled={busy || !!editor} />
				</article>
			))}
		</section>
	);
}
