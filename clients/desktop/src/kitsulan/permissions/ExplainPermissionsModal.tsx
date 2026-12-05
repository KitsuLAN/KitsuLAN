// SPDX-License-Identifier: AGPL-3.0-or-later

import * as Modal from '@app/features/app/components/dialogs/Modal';
import {
	getOverrideMemberLabel,
	selectOverrideMembers,
} from '@app/features/app/components/dialogs/shared/AddOverrideMemberSearch';
import popoutStyles from '@app/features/app/components/dialogs/shared/AddOverridePopout.module.css';
import {EVERYONE_MENTION} from '@app/features/app/config/I18nDisplayConstants';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import Channels from '@app/features/channel/state/Channels';
import Guilds from '@app/features/guild/state/Guilds';
import GuildMembers from '@app/features/member/state/GuildMembers';
import MemberSearch, {type SearchContext} from '@app/features/member/state/MemberSearch';
import {getPermissionTitleDescriptor} from '@app/features/permissions/utils/PermissionLabelDescriptors';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import * as ModalCommands from '@app/features/ui/commands/ModalCommands';
import {modal} from '@app/features/ui/commands/ModalCommands';
import {Avatar} from '@app/features/ui/components/Avatar';
import {
	SearchableListPopout,
	type SearchableListPopoutItem,
} from '@app/features/ui/popover/searchable_list_popout/SearchableListPopout';
import {connectErrorText} from '@app/kitsulan/ErrorTexts';
import {fluxerPermission} from '@app/kitsulan/gateway/translate/Common';
import styles from '@app/kitsulan/permissions/ExplainPermissionsModal.module.css';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {PermissionSource, type PermissionVerdict} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {CheckIcon, XIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';
import {useEffect, useMemo, useRef, useState} from 'react';

/**
 * «Почему нет права» (Р361): ядро разбирает права участника в канале теми же правилами, что проверка
 * (`GuildService.ExplainPermissions`), окно показывает у каждого права, что его решило. Свои права видит
 * каждый; чужие — с «Управлять ролями».
 */

const MODAL_KEY = 'kitsulan-explain-permissions';
const MEMBERS_LIMIT = 10;
const WORKER_RESULT_LIMIT = 25;
const SERVER_DEBOUNCE_MS = 300;

export const CHECK_MEMBER = msg({
	message: 'Check a member',
	comment: 'Button and dialog title on the channel permissions tab (KitsuLAN): shows why a member has or lacks each permission.',
});
const DESCRIPTION = msg({
	message: 'Why a member has or lacks each permission here, by the same rules the server checks.',
	comment: 'Description in the Check a member dialog (KitsuLAN).',
});
const SELF_ONLY = msg({
	message: 'These are your permissions. Checking other members needs Manage roles.',
	comment: 'Shown in the Check a member dialog (KitsuLAN) to someone who cannot check other members.',
});
const YOU = msg({message: 'You', comment: 'The current user, chosen in the Check a member dialog.'});
const CHOOSE = msg({
	message: 'Choose a member',
	comment: 'Button in the Check a member dialog (KitsuLAN) that opens member search.',
});
const SEARCH = msg({message: 'Search members…', comment: 'Search placeholder in the Check a member dialog (KitsuLAN).'});
const SEARCH_LABEL = msg({
	message: 'Search members',
	comment: 'Accessible label of member search in the Check a member dialog.',
});
const MEMBERS = msg({message: 'Members', comment: 'Heading of the member list in the Check a member dialog.'});
const NO_MATCHES = msg({message: 'No matches', comment: 'Member search in the Check a member dialog found nobody.'});
const LOADING = msg({message: 'Checking…', comment: 'The Check a member dialog (KitsuLAN) waits for the server.'});
const ALLOWED = msg({message: 'Allowed', comment: 'Accessible label of a permission the member has.'});
const DENIED = msg({message: 'Not allowed', comment: 'Accessible label of a permission the member lacks.'});
const CLOSE = msg({message: 'Close', comment: 'Closes the Check a member dialog.'});

const OWNER = msg({message: 'Community owner: every permission', comment: 'Why a member has a permission (KitsuLAN).'});
const ADMINISTRATOR = msg({
	message: 'Administrator through the {role} role: every permission',
	comment: 'Why a member has a permission (KitsuLAN). {role} is a role name.',
});
const ROLE = msg({
	message: 'Granted by the {role} role',
	comment: 'Why a member has a permission (KitsuLAN). {role} is a role name.',
});
const NO_ROLE = msg({message: 'None of their roles grant it', comment: 'Why a member lacks a permission (KitsuLAN).'});
const EVERYONE_ALLOWED = msg({
	message: 'Allowed for {everyoneMention} {place}',
	comment:
		'Why a member has a permission (KitsuLAN): a channel override. {everyoneMention} is the literal @everyone token and must not be translated. {place} is "in this channel" or "in the X category".',
});
const EVERYONE_DENIED = msg({
	message: 'Denied for {everyoneMention} {place}',
	comment:
		'Why a member lacks a permission (KitsuLAN): a channel override. {everyoneMention} is the literal @everyone token and must not be translated. {place} is "in this channel" or "in the X category".',
});
const ROLE_ALLOWED = msg({
	message: 'Allowed for the {role} role {place}',
	comment: 'Why a member has a permission (KitsuLAN): a channel override for a role. {place} is "in this channel" or "in the X category".',
});
const ROLE_DENIED = msg({
	message: 'Denied for the {role} role {place}',
	comment: 'Why a member lacks a permission (KitsuLAN): a channel override for a role. {place} is "in this channel" or "in the X category".',
});
const MEMBER_ALLOWED = msg({
	message: 'Allowed for this member {place}',
	comment: 'Why a member has a permission (KitsuLAN): a channel override for the member. {place} is "in this channel" or "in the X category".',
});
const MEMBER_DENIED = msg({
	message: 'Denied for this member {place}',
	comment: 'Why a member lacks a permission (KitsuLAN): a channel override for the member. {place} is "in this channel" or "in the X category".',
});
const NO_VIEW = msg({
	message: 'Cannot view the channel, so every other permission in it is removed',
	comment: 'Why a member lacks a permission in a channel they cannot view (KitsuLAN).',
});
const TIMED_OUT = msg({
	message: 'Timed out: communicating is off until the timeout ends',
	comment: 'Why a member lacks a permission (KitsuLAN): a moderator timed them out.',
});
const SECOND_FACTOR_REQUIRED = msg({
	message: 'No two-factor authentication: this community removes moderation permissions without it',
	comment: 'Why a member lacks a permission (KitsuLAN): the community requires moderators to have two-factor authentication (an authenticator app or a passkey), and this member has neither.',
});
const THIS_CHANNEL = msg({message: 'in this channel', comment: 'Fills {place} in permission reasons (KitsuLAN).'});
const IN_CATEGORY = msg({
	message: 'in the {name} category',
	comment: 'Fills {place} in permission reasons (KitsuLAN): the override comes from the category. {name} is the category name.',
});

interface Target {
	userId: string;
	label: string;
}

type Load =
	| {kind: 'loading'}
	| {kind: 'ready'; verdicts: ReadonlyArray<PermissionVerdict>}
	| {kind: 'error'; text: string};

interface ExplainPermissionsModalProps {
	guildId: string;
	channelId: string;
	canCheckOthers: boolean;
}

function reason(i18n: I18n, verdict: PermissionVerdict, guildId: string, channelId: string): string {
	const role = Guilds.getGuild(guildId)?.roles[id(verdict.sourceId)]?.name ?? id(verdict.sourceId);
	const from = id(verdict.sourceChannelId);
	const place =
		from === channelId ? i18n._(THIS_CHANNEL) : i18n._(IN_CATEGORY, {name: Channels.getChannel(from)?.name ?? from});
	switch (verdict.source) {
		case PermissionSource.OWNER:
			return i18n._(OWNER);
		case PermissionSource.ADMINISTRATOR:
			return i18n._(ADMINISTRATOR, {role});
		case PermissionSource.ROLE:
			return i18n._(ROLE, {role});
		case PermissionSource.NO_ROLE:
			return i18n._(NO_ROLE);
		case PermissionSource.CHANNEL_EVERYONE:
			return i18n._(verdict.allowed ? EVERYONE_ALLOWED : EVERYONE_DENIED, {
				everyoneMention: EVERYONE_MENTION,
				place,
			});
		case PermissionSource.CHANNEL_ROLE:
			return i18n._(verdict.allowed ? ROLE_ALLOWED : ROLE_DENIED, {role, place});
		case PermissionSource.CHANNEL_MEMBER:
			return i18n._(verdict.allowed ? MEMBER_ALLOWED : MEMBER_DENIED, {place});
		case PermissionSource.NO_VIEW:
			return i18n._(NO_VIEW);
		case PermissionSource.TIMED_OUT:
			return i18n._(TIMED_OUT);
		case PermissionSource.SECOND_FACTOR_REQUIRED:
			return i18n._(SECOND_FACTOR_REQUIRED);
		default:
			return '';
	}
}

/** Поиск участника — как в «Добавить переопределение» Fluxer, только участники. */
const MemberPicker = observer(({guildId, onSelect}: {guildId: string; onSelect: (target: Target) => void}) => {
	const {i18n} = useLingui();
	const [query, setQuery] = useState('');
	const [found, setFound] = useState<Array<string>>([]);
	const context = useRef<SearchContext | null>(null);
	const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
	useEffect(() => {
		const search = MemberSearch.getSearchContext(
			(results) => setFound(results.map((result) => result.id)),
			WORKER_RESULT_LIMIT,
		);
		context.current = search;
		return () => {
			search.destroy();
			context.current = null;
			if (timer.current) clearTimeout(timer.current);
		};
	}, []);
	useEffect(() => {
		const trimmed = query.trim();
		if (timer.current) {
			clearTimeout(timer.current);
			timer.current = null;
		}
		if (trimmed.length === 0) {
			context.current?.cancelSearch();
			setFound([]);
			return;
		}
		context.current?.beginSearch(trimmed, {guild: guildId});
		if (GuildMembers.isGuildFullyLoaded(guildId)) return;
		timer.current = setTimeout(() => {
			timer.current = null;
			void MemberSearch.fetchMembersInBackground(trimmed, [guildId], guildId);
		}, SERVER_DEBOUNCE_MS);
	}, [query, guildId]);
	const members = selectOverrideMembers({
		cachedMembers: GuildMembers.getMembers(guildId),
		workerMemberIds: found,
		resolveMember: (userId) => GuildMembers.getMember(guildId, userId),
		excludedIds: new Set(),
		guildId,
		query,
		limit: MEMBERS_LIMIT,
	});
	const items: Array<SearchableListPopoutItem> = members.map((member) => {
		const label = getOverrideMemberLabel(member, guildId);
		return {
			id: member.user.id,
			ariaLabel: label,
			searchValues: [label, member.user.username, member.user.id],
			onSelect: () => onSelect({userId: member.user.id, label}),
			render: () => (
				<>
					<Avatar user={member.user} size={16} className={popoutStyles.avatar} guildId={guildId} />
					<span className={popoutStyles.itemLabel}>{label}</span>
				</>
			),
		};
	});
	return (
		<SearchableListPopout
			className={styles.picker}
			searchClassName={popoutStyles.searchContainer}
			scrollerClassName={styles.pickerScroller}
			sectionClassName={popoutStyles.section}
			sectionHeadingClassName={popoutStyles.sectionHeader}
			optionClassName={popoutStyles.itemButton}
			emptyStateClassName={popoutStyles.emptyState}
			placeholder={i18n._(SEARCH)}
			searchInputAriaLabel={i18n._(SEARCH_LABEL)}
			listAriaLabel={i18n._(MEMBERS)}
			noResultsLabel={i18n._(NO_MATCHES)}
			sections={[{id: 'members', heading: i18n._(MEMBERS), items}]}
			onSearchQueryChange={setQuery}
			disableInternalFiltering={true}
		/>
	);
});

const ExplainPermissionsModal = observer(({guildId, channelId, canCheckOthers}: ExplainPermissionsModalProps) => {
	const {i18n} = useLingui();
	const api = useMemo(() => createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token), []);
	const [target, setTarget] = useState<Target | null>(null);
	const [picking, setPicking] = useState(false);
	const [load, setLoad] = useState<Load>({kind: 'loading'});
	useEffect(() => {
		const controller = new AbortController();
		setLoad({kind: 'loading'});
		api.guild
			.explainPermissions(
				{
					guildId: snowflake(guildId),
					channelId: snowflake(channelId),
					userId: target === null ? 0n : snowflake(target.userId),
				},
				{signal: controller.signal},
			)
			.then((response) => setLoad({kind: 'ready', verdicts: response.permissions}))
			.catch((error: unknown) => {
				if (!controller.signal.aborted) setLoad({kind: 'error', text: connectErrorText(error)});
			});
		return () => controller.abort();
	}, [api, guildId, channelId, target]);
	const close = () => ModalCommands.popWithKey(MODAL_KEY);
	// Только права, которые интерфейс Fluxer показывает: у них есть пара и подпись.
	const rows =
		load.kind === 'ready'
			? load.verdicts.flatMap((verdict) => {
					const flag = fluxerPermission(verdict.permission);
					const title = flag === undefined ? null : getPermissionTitleDescriptor(flag, 'channel');
					return title === null ? [] : [{verdict, title: i18n._(title)}];
				})
			: [];
	return (
		<Modal.Root size="small" centered onClose={close}>
			<Modal.Header title={i18n._(CHECK_MEMBER)} />
			<Modal.Content>
				<Modal.ContentLayout>
					<Modal.Description>{i18n._(canCheckOthers ? DESCRIPTION : SELF_ONLY)}</Modal.Description>
					{canCheckOthers && (
						<div className={styles.target}>
							<span className={styles.targetName}>{target?.label ?? i18n._(YOU)}</span>
							<Button variant="secondary" small onClick={() => setPicking(!picking)}>
								{i18n._(CHOOSE)}
							</Button>
						</div>
					)}
					{canCheckOthers && picking && (
						<MemberPicker
							guildId={guildId}
							onSelect={(next) => {
								setTarget(next);
								setPicking(false);
							}}
						/>
					)}
					{load.kind === 'loading' && <p className={styles.status}>{i18n._(LOADING)}</p>}
					{load.kind === 'error' && <p className={styles.error}>{load.text}</p>}
					{load.kind === 'ready' && (
						<ul className={styles.list}>
							{rows.map(({verdict, title}) => (
								<li key={verdict.permission} className={styles.row}>
									{verdict.allowed ? (
										<CheckIcon className={styles.allowed} weight="bold" aria-label={i18n._(ALLOWED)} />
									) : (
										<XIcon className={styles.denied} weight="bold" aria-label={i18n._(DENIED)} />
									)}
									<div className={styles.text}>
										<span className={styles.title}>{title}</span>
										<span className={styles.reason}>{reason(i18n, verdict, guildId, channelId)}</span>
									</div>
								</li>
							))}
						</ul>
					)}
				</Modal.ContentLayout>
			</Modal.Content>
			<Modal.Footer>
				<Button variant="secondary" onClick={close}>
					{i18n._(CLOSE)}
				</Button>
			</Modal.Footer>
		</Modal.Root>
	);
});

export function openExplainPermissionsModal(props: ExplainPermissionsModalProps): void {
	ModalCommands.popWithKey(MODAL_KEY);
	ModalCommands.pushWithKey(
		modal(() => <ExplainPermissionsModal {...props} />),
		MODAL_KEY,
	);
}
