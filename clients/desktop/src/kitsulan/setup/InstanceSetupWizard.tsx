// SPDX-License-Identifier: AGPL-3.0-or-later

import {AuthShell} from '@app/features/app/components/layout/AuthShell';
import styles from '@app/features/app/components/setup/SelfHostedSetupWizardGate.module.css';
import {StepHeader} from '@app/features/app/components/setup/SetupWizardSteps';
import InstanceSnapshotStore from '@app/features/app/state/InstanceSnapshotStore';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import * as AuthenticationCommands from '@app/features/auth/commands/AuthenticationCommands';
import {AuthCardContainer} from '@app/features/auth/flow/AuthCardContainer';
import {Button} from '@app/features/ui/button/Button';
import * as TextCopyCommands from '@app/features/ui/commands/TextCopyCommands';
import {Input} from '@app/features/ui/components/form/FormInput';
import {Scroller} from '@app/features/ui/components/Scroller';
import {RadioGroup} from '@app/features/ui/radio_group/RadioGroup';
import {clientInfo, deviceName, userPartial} from '@app/kitsulan/rest/Convert';
import {createKitsulanApi, kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {RegistrationMode} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';
import type {SetupInstanceResponse} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useState} from 'react';

/**
 * Первоначальная настройка инстанса KitsuLAN (Р27): код настройки → имя и режим регистрации →
 * аккаунт администратора → коды восстановления → вход. Один вызов `SetupInstance` вместо
 * двадцати шагов мастера Fluxer с его админским API.
 */

type Step = 'code' | 'instance' | 'account' | 'recovery';

const CODE_TITLE = msg`Enter the setup code`;
const CODE_BODY = msg`Run this command on the server to get a new setup code. It expires in 10 minutes and replaces the previous code on this node.`;
const CODE_COMMAND = 'docker compose -f deploy/compose.yaml exec core kitsulan-admin setup-code';
const CODE_LABEL = msg`Setup code`;
const INSTANCE_TITLE = msg`Give this instance a name`;
const INSTANCE_BODY = msg`People see this name when they add your instance and in invites.`;
const INSTANCE_NAME_LABEL = msg`Instance name`;
const REGISTRATION_LABEL = msg`Who can sign up`;
const REGISTRATION_INVITE = msg`By invite`;
const REGISTRATION_INVITE_DESC = msg`An invite to the instance or to any of its communities is needed`;
const REGISTRATION_OPEN = msg`Anyone with the address`;
const REGISTRATION_OPEN_DESC = msg`Anyone who knows the address can sign up`;
const REGISTRATION_CLOSED = msg`Nobody`;
const REGISTRATION_CLOSED_DESC = msg`Only the administrator adds new people`;
const ACCOUNT_TITLE = msg`Create the administrator account`;
const ACCOUNT_BODY = msg`This account manages the instance. You sign in with a username and password, no email needed.`;
const USERNAME_LABEL = msg`Username`;
const DISPLAY_NAME_LABEL = msg`Display name`;
const PASSWORD_LABEL = msg`Password`;
const RECOVERY_TITLE = msg`Save your recovery codes`;
const RECOVERY_BODY = msg`Each code lets you back in once if you forget the password. Keep them somewhere safe: they are shown only now. You can make new ones later in settings.`;
const COPY = msg`Copy`;
const NEXT = msg`Next`;
const BACK = msg`Back`;
const CREATE = msg`Set up the instance`;
const FINISH = msg`I saved them, continue`;
const REQUIRED = msg`Fill this in`;

export const InstanceSetupWizard = observer(() => {
	const {i18n} = useLingui();
	const [step, setStep] = useState<Step>('code');
	const [code, setCode] = useState('');
	const [name, setName] = useState('');
	const [registration, setRegistration] = useState<RegistrationMode>(RegistrationMode.INVITE_ONLY);
	const [username, setUsername] = useState('');
	const [displayName, setDisplayName] = useState('');
	const [password, setPassword] = useState('');
	const [errors, setErrors] = useState<Record<string, string>>({});
	const [busy, setBusy] = useState(false);
	const [result, setResult] = useState<SetupInstanceResponse | null>(null);
	const apiEndpoint = RuntimeConfig.getSnapshotOrNull()?.apiEndpoint ?? window.location.origin;

	const require = (fields: Record<string, string>): boolean => {
		const missing = Object.fromEntries(
			Object.entries(fields)
				.filter(([, value]) => value.trim() === '')
				.map(([field]) => [field, i18n._(REQUIRED)]),
		);
		setErrors(missing);
		return Object.keys(missing).length === 0;
	};

	// Ошибки ядра — у своих полей; код настройки проверяется только здесь, при создании.
	const setup = async () => {
		if (!require({username, password})) return;
		setBusy(true);
		try {
			const response = await createKitsulanApi(apiEndpoint).instance.setupInstance({
				setupCode: code.trim(),
				instanceName: name.trim(),
				registration,
				adminUsername: username.trim(),
				adminPassword: password,
				adminDisplayName: displayName.trim(),
				deviceName: deviceName(),
				client: clientInfo(),
			});
			setResult(response);
			setStep('recovery');
		} catch (error) {
			const detail = kitsulanError(error);
			const byField: Record<string, string> = {};
			for (const violation of detail?.fieldViolations ?? []) {
				byField[violation.field.replace(/^admin_/, '').replace('setup_code', 'code')] = violation.description;
			}
			if (Object.keys(byField).length === 0) byField.form = detail?.message ?? String(error);
			setErrors(byField);
			if (byField.code) setStep('code');
			else if (byField.instance_name) setStep('instance');
		} finally {
			setBusy(false);
		}
	};

	// Настройка завершена: перечитать описание инстанса и войти полученной сессией.
	const finish = async () => {
		if (result?.session == null || result.admin == null) return;
		setBusy(true);
		try {
			const {snapshot} = await InstanceSnapshotStore.refresh({input: apiEndpoint, signal: null});
			await AuthenticationCommands.completeLogin(
				{
					token: result.session.token,
					userId: result.admin.userId.toString(),
					userData: userPartial(result.admin) as never,
					runtimeSnapshot: snapshot,
				},
				{redirectPath: '/channels/@me'},
			);
		} finally {
			setBusy(false);
		}
	};

	const field = (key: string) => errors[key] ?? undefined;
	let body: React.ReactNode;
	let footer: React.ReactNode;
	switch (step) {
		case 'code':
			body = (
				<div className={styles.step}>
					<StepHeader title={i18n._(CODE_TITLE)} body={i18n._(CODE_BODY)} />
					<div className={styles.codeRow}>
						<code dir="ltr" className={styles.codeBlock}>
							{CODE_COMMAND}
						</code>
						<Button variant="secondary" small onClick={() => TextCopyCommands.copy(i18n, CODE_COMMAND)}>
							{i18n._(COPY)}
						</Button>
					</div>
					<Input
						label={i18n._(CODE_LABEL)}
						value={code}
						onChange={(event) => setCode(event.target.value)}
						autoComplete="off"
						spellCheck={false}
						className={styles.monospaceInput}
						error={field('code')}
					/>
				</div>
			);
			footer = <Button onClick={() => require({code}) && setStep('instance')}>{i18n._(NEXT)}</Button>;
			break;
		case 'instance':
			body = (
				<div className={styles.step}>
					<StepHeader title={i18n._(INSTANCE_TITLE)} body={i18n._(INSTANCE_BODY)} />
					<Input
						label={i18n._(INSTANCE_NAME_LABEL)}
						value={name}
						onChange={(event) => setName(event.target.value)}
						maxLength={64}
						error={field('instance_name') ?? field('name')}
					/>
					<p className={styles.body}>{i18n._(REGISTRATION_LABEL)}</p>
					<RadioGroup<RegistrationMode>
						aria-label={i18n._(REGISTRATION_LABEL)}
						value={registration}
						onChange={setRegistration}
						options={[
							{value: RegistrationMode.INVITE_ONLY, name: i18n._(REGISTRATION_INVITE), desc: i18n._(REGISTRATION_INVITE_DESC)},
							{value: RegistrationMode.OPEN, name: i18n._(REGISTRATION_OPEN), desc: i18n._(REGISTRATION_OPEN_DESC)},
							{value: RegistrationMode.CLOSED, name: i18n._(REGISTRATION_CLOSED), desc: i18n._(REGISTRATION_CLOSED_DESC)},
						]}
					/>
				</div>
			);
			footer = (
				<>
					<Button variant="secondary" onClick={() => setStep('code')}>
						{i18n._(BACK)}
					</Button>
					<Button onClick={() => require({name}) && setStep('account')}>{i18n._(NEXT)}</Button>
				</>
			);
			break;
		case 'account':
			body = (
				<div className={styles.step}>
					<StepHeader title={i18n._(ACCOUNT_TITLE)} body={i18n._(ACCOUNT_BODY)} />
					<Input
						label={i18n._(USERNAME_LABEL)}
						value={username}
						onChange={(event) => setUsername(event.target.value)}
						autoComplete="username"
						autoCapitalize="none"
						spellCheck={false}
						error={field('username')}
					/>
					<Input
						label={i18n._(DISPLAY_NAME_LABEL)}
						value={displayName}
						onChange={(event) => setDisplayName(event.target.value)}
						error={field('display_name')}
					/>
					<Input
						label={i18n._(PASSWORD_LABEL)}
						type="password"
						value={password}
						onChange={(event) => setPassword(event.target.value)}
						autoComplete="new-password"
						error={field('password')}
					/>
					{errors.form && (
						<p className={styles.alert} role="alert">
							{errors.form}
						</p>
					)}
				</div>
			);
			footer = (
				<>
					<Button variant="secondary" disabled={busy} onClick={() => setStep('instance')}>
						{i18n._(BACK)}
					</Button>
					<Button submitting={busy} onClick={() => void setup()}>
						{i18n._(CREATE)}
					</Button>
				</>
			);
			break;
		case 'recovery': {
			const codes = result?.recoveryCodes ?? [];
			body = (
				<div className={styles.step}>
					<StepHeader title={i18n._(RECOVERY_TITLE)} body={i18n._(RECOVERY_BODY)} />
					<div className={styles.codeRow}>
						<code dir="ltr" className={styles.codeBlock}>
							{codes.join('\n')}
						</code>
						<Button variant="secondary" small onClick={() => TextCopyCommands.copy(i18n, codes.join('\n'))}>
							{i18n._(COPY)}
						</Button>
					</div>
				</div>
			);
			footer = (
				<Button submitting={busy} onClick={() => void finish()}>
					{i18n._(FINISH)}
				</Button>
			);
			break;
		}
	}

	return (
		<AuthShell mobile={false} backdropUrl={null}>
			<AuthCardContainer cardClassName={styles.card} contentClassName={styles.cardBody}>
				<div className={styles.cardInner}>
					<Scroller className={styles.contentScroller} contentClassName={styles.contentFrame}>
						<div className={styles.content}>{body}</div>
					</Scroller>
					<div className={styles.footer}>
						<div className={styles.footerPrimary}>{footer}</div>
					</div>
				</div>
			</AuthCardContainer>
		</AuthShell>
	);
});
