// SPDX-License-Identifier: AGPL-3.0-or-later
// «Сервер → Люди» (Ш9а, Р125): люди сервера — только администратору. Поиск по началу имени, у каждого —
// администратор ли, отключён ли, сколько устройств, когда входил. Отключить (с причиной — она уходит в
// журнал инстанса, Р149) и включить снова. Остальное администрирование — `kitsulan-admin` на сервере
// (Р154): сброс доступа, выдача администратора, настройки, журнал.

import Users from '@app/features/user/state/Users';
import {getFormattingLocale} from '@app/features/user/utils/LocaleUtils';
import {Button} from '@app/features/ui/button/Button';
import {homeApi} from '@app/kitsulan/home/HomeStore';
import pageStyles from '@app/kitsulan/page/PageEditor.module.css';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import styles from '@app/kitsulan/server/PeopleTab.module.css';
import type {InstanceUser} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useEffect, useRef, useState} from 'react';

const PAGE = 100;

const TITLE = msg({message: 'People of the server', comment: 'Heading of the server people settings tab.'});
const INTRO = msg({
	message:
		'Disabling an account closes sign-in and every session of the person; their messages and communities stay, and enabling brings everything back. Resetting access, granting the server admin and the audit log are in kitsulan-admin on the server.',
	comment: 'Explanation at the top of the server people settings tab; kitsulan-admin is a command name, keep it as is.',
});
const SEARCH = msg({message: 'Name begins with', comment: 'Search field of the server people tab.'});
const ADMIN = msg({message: 'Server admin', comment: 'Badge of a person who is an admin of the whole server.'});
const DISABLED = msg({
	message: 'Account disabled',
	comment: 'Badge of a person whose account the server admin disabled.',
});
const YOU = msg({message: 'You', comment: 'Badge of the current user in the server people list.'});
const DEVICES = msg({message: 'Devices: {count}', comment: 'How many signed-in devices the person has.'});
const LAST_SEEN = msg({message: 'Last seen {date}', comment: 'When the person last used any of their devices.'});
const NEVER_SEEN = msg({message: 'No sessions', comment: 'The person has no signed-in devices.'});
const DISABLE = msg({message: 'Disable…', comment: 'Button: start disabling an account; asks for a reason next.'});
const REASON = msg({
	message: 'Reason for the audit log (optional)',
	comment: 'Field shown before disabling an account: the reason goes to the server audit log.',
});
const CONFIRM_DISABLE = msg({message: 'Disable the account', comment: 'Button: confirm disabling an account.'});
const CANCEL = msg({message: 'Cancel', comment: 'Button: do not disable the account.'});
const ENABLE = msg({message: 'Enable', comment: 'Button: enable a disabled account again.'});
const MORE = msg({message: 'Show more', comment: 'Button: load the next page of people.'});
const NOBODY = msg({message: 'Nobody found', comment: 'Server people search found no one.'});
const LOAD_FAILED = msg({message: 'Could not load the people', comment: 'Error when the server people list did not load.'});
const ACTION_FAILED = msg({message: 'Could not change the account', comment: 'Error when disabling or enabling failed.'});

const date = (ms: bigint): string =>
	new Date(Number(ms)).toLocaleDateString(getFormattingLocale(), {day: 'numeric', month: 'short', year: 'numeric'});

interface PersonProps {
	readonly person: InstanceUser;
	readonly onChanged: (person: InstanceUser) => void;
	readonly onError: (text: string) => void;
}

const Person = observer(({person, onChanged, onError}: PersonProps) => {
	const {i18n} = useLingui();
	const [asking, setAsking] = useState(false);
	const [reason, setReason] = useState('');
	const [busy, setBusy] = useState(false);
	const user = person.user;
	if (user === undefined) return null;
	const self = Users.currentUserId === user.userId.toString();
	const disabled = person.deactivatedAtMs > 0n;

	const act = async (enable: boolean) => {
		setBusy(true);
		try {
			const response = enable
				? await homeApi().instance.reactivateUser({userId: user.userId})
				: await homeApi().instance.deactivateUser({userId: user.userId, reason: reason.trim()});
			if (response.user) onChanged(response.user);
			setAsking(false);
			setReason('');
		} catch (error: unknown) {
			onError(kitsulanError(error)?.message || i18n._(ACTION_FAILED));
		} finally {
			setBusy(false);
		}
	};

	return (
		<div className={styles.person} data-flx="kitsulan.server-person">
			<div className={styles.line}>
				<div className={styles.who}>
					<span className={styles.name}>{user.displayName || user.username}</span>
					<span className={styles.username}>@{user.username}</span>
					{person.admin && <span className={styles.badge}>{i18n._(ADMIN)}</span>}
					{disabled && <span className={styles.badgeDanger}>{i18n._(DISABLED)}</span>}
					{self && <span className={styles.badge}>{i18n._(YOU)}</span>}
				</div>
				{!self &&
					!asking &&
					(disabled ? (
						<Button small variant="secondary" submitting={busy} onClick={() => void act(true)}>
							{i18n._(ENABLE)}
						</Button>
					) : (
						<Button small variant="secondary" onClick={() => setAsking(true)}>
							{i18n._(DISABLE)}
						</Button>
					))}
			</div>
			<p className={pageStyles.hint}>
				{[
					i18n._(DEVICES, {count: person.devices}),
					person.lastSeenAtMs > 0n ? i18n._(LAST_SEEN, {date: date(person.lastSeenAtMs)}) : i18n._(NEVER_SEEN),
				].join(' · ')}
			</p>
			{asking && (
				<div className={styles.line}>
					<input
						className={`${pageStyles.input} ${styles.reason}`}
						value={reason}
						maxLength={500}
						placeholder={i18n._(REASON)}
						aria-label={i18n._(REASON)}
						onChange={(event) => setReason(event.target.value)}
					/>
					<Button small variant="danger" submitting={busy} onClick={() => void act(false)}>
						{i18n._(CONFIRM_DISABLE)}
					</Button>
					<Button small variant="ghost" disabled={busy} onClick={() => setAsking(false)}>
						{i18n._(CANCEL)}
					</Button>
				</div>
			)}
		</div>
	);
});

const PeopleTab = observer(() => {
	const {i18n} = useLingui();
	const [query, setQuery] = useState('');
	const [people, setPeople] = useState<Array<InstanceUser> | null>(null);
	const [more, setMore] = useState(false);
	const [error, setError] = useState<string | null>(null);
	// Ответ на прежний запрос поиска, пришедший позже нового, не должен его затирать.
	const request = useRef(0);

	const load = async (after: bigint) => {
		const seq = ++request.current;
		try {
			const response = await homeApi().instance.listUsers({query, limit: PAGE, afterUserId: after});
			if (seq !== request.current) return;
			setPeople((current) => (after === 0n ? response.users : [...(current ?? []), ...response.users]));
			setMore(response.users.length === PAGE);
			setError(null);
		} catch (failure: unknown) {
			if (seq === request.current) setError(kitsulanError(failure)?.message || i18n._(LOAD_FAILED));
		}
	};

	useEffect(() => {
		const timer = setTimeout(() => void load(0n), query === '' ? 0 : 250);
		return () => clearTimeout(timer);
	}, [query]);

	const replace = (changed: InstanceUser) =>
		setPeople((current) =>
			(current ?? []).map((person) => (person.user?.userId === changed.user?.userId ? changed : person)),
		);
	const last = people?.[people.length - 1]?.user?.userId ?? 0n;

	return (
		<div className={pageStyles.editor} data-flx="kitsulan.server-people">
			<h2 className={styles.title}>{i18n._(TITLE)}</h2>
			<p className={pageStyles.hint}>{i18n._(INTRO)}</p>
			<label className={pageStyles.field}>
				<span className={pageStyles.fieldLabel}>{i18n._(SEARCH)}</span>
				<input
					className={pageStyles.input}
					value={query}
					maxLength={64}
					onChange={(event) => setQuery(event.target.value)}
				/>
			</label>
			{error && <div className={pageStyles.error}>{error}</div>}
			{people?.length === 0 && <p className={pageStyles.hint}>{i18n._(NOBODY)}</p>}
			{people?.map((person) => (
				<Person key={person.user?.userId.toString()} person={person} onChanged={replace} onError={setError} />
			))}
			{more && (
				<button type="button" className={pageStyles.addInline} onClick={() => void load(last)}>
					{i18n._(MORE)}
				</button>
			)}
		</div>
	);
});

export default PeopleTab;
