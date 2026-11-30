// SPDX-License-Identifier: AGPL-3.0-or-later
// Наследники сообщества (Р288) — раздел «Обзора» рядом с передачей владения. Владелец выбирает до трёх
// участников по порядку (поиск — тот же, что у передачи владения Fluxer), меняет порядок, убирает и
// задаёт срок отсутствия; каждое изменение сразу уходит ядру (`SetGuildHeirs`). Остальным, кто открыл
// настройки, — очередь без правки.

import {
	getOverrideMemberLabel,
	selectOverrideMembers,
} from '@app/features/app/components/dialogs/shared/AddOverrideMemberSearch';
import Authentication from '@app/features/auth/state/Authentication';
import {SettingsSection} from '@app/features/guild/components/modals/guild_tabs/guild_overview_tab/components/GuildOverviewTabSettingsSection';
import Guilds from '@app/features/guild/state/Guilds';
import type {GuildMember} from '@app/features/member/models/GuildMember';
import GuildMembers from '@app/features/member/state/GuildMembers';
import MemberSearch from '@app/features/member/state/MemberSearch';
import {Button} from '@app/features/ui/button/Button';
import {Avatar} from '@app/features/ui/components/Avatar';
import {Combobox, type ComboboxOption} from '@app/features/ui/components/form/FormCombobox';
import {CompactComboboxRow} from '@app/features/user/components/modals/tabs/components/CompactComboboxRow';
import Users from '@app/features/user/state/Users';
import styles from '@app/kitsulan/guild/GuildHeirsSection.module.css';
import GuildHeirs, {INHERIT_DAYS, MAX_HEIRS} from '@app/kitsulan/guild/GuildHeirs';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {ArrowDownIcon, ArrowUpIcon, XIcon} from '@phosphor-icons/react';
import {observer} from 'mobx-react-lite';
import {useEffect, useState} from 'react';

const TITLE = msg({message: 'Heirs', comment: 'Community settings section: who inherits the community.'});
const OWNER_DESCRIPTION = msg({
	message:
		'If you delete your account, stay away longer than the term below, or a server admin disables you for more than 7 days, ownership passes to the first heir who is still in the community. Everyone in the community sees the heirs; an heir can decline.',
	comment: 'Description of the community heirs section for the owner.',
});
const MEMBER_DESCRIPTION = msg({
	message: 'Who becomes the owner if the current one leaves for good.',
	comment: 'Description of the community heirs section for people who are not the owner.',
});
const NO_HEIRS = msg({message: 'No heirs yet.', comment: 'The community has no heirs.'});
const ADD_HEIR = msg({message: 'Add an heir', comment: 'Member search placeholder in the community heirs section.'});
const AWAY_TERM = msg({
	message: 'Pass ownership if I am away for',
	comment: 'Label of the owner absence term in the community heirs section.',
});
const DAYS = msg({message: '{days} days', comment: 'Owner absence term option in the community heirs section.'});
const NEVER = msg({
	message: 'Do not pass for absence',
	comment: 'Owner absence term option: ownership never passes because of absence.',
});
const MOVE_UP = msg({message: 'Move up'});
const MOVE_DOWN = msg({message: 'Move down'});
const REMOVE = msg({message: 'Remove'});

const MEMBER_LIMIT = 10;
const SEARCH_DEBOUNCE_MS = 300;

interface MemberOption extends ComboboxOption<string | null> {
	member: GuildMember;
}

/** Поиск участников — как у передачи владения Fluxer: кэш, поиск в фоне, догрузка. */
function useMemberSearch(guildId: string, query: string): Array<string> {
	const [ids, setIds] = useState<Array<string>>([]);
	useEffect(() => {
		const trimmed = query.trim();
		if (!trimmed) {
			setIds([]);
			return;
		}
		const context = MemberSearch.getSearchContext((results) => setIds(results.map((result) => result.id)), MEMBER_LIMIT);
		context.beginSearch(trimmed, {guild: guildId});
		const timer = setTimeout(() => {
			if (!GuildMembers.isGuildFullyLoaded(guildId)) {
				void MemberSearch.fetchMembersInBackground(trimmed, [guildId], guildId);
			}
		}, SEARCH_DEBOUNCE_MS);
		return () => {
			clearTimeout(timer);
			context.destroy();
		};
	}, [query, guildId]);
	return ids;
}

export const GuildHeirsSection = observer(({guildId}: {guildId: string}) => {
	const {i18n} = useLingui();
	const guild = Guilds.getGuild(guildId);
	const {heirIds, inheritAfterDays} = GuildHeirs.get(guildId);
	const currentUserId = Authentication.currentUserId;
	const [query, setQuery] = useState('');
	const [error, setError] = useState<string | null>(null);
	const searchIds = useMemberSearch(guildId, query);

	// Карточки наследников: участник может быть ещё не в кэше.
	useEffect(() => {
		const missing = heirIds.filter((id) => GuildMembers.getMember(guildId, id) == null);
		if (missing.length > 0) GuildMembers.fetchMembers(guildId, {userIds: missing}).catch(() => {});
	}, [guildId, heirIds]);

	if (guild == null) return null;
	const isOwner = guild.ownerId === currentUserId;

	const save = (ids: ReadonlyArray<string>, days: number) => {
		setError(null);
		GuildHeirs.save(guildId, ids, days).catch((cause: unknown) => {
			setError(kitsulanError(cause)?.fieldViolations[0]?.description || String(cause));
		});
	};
	const move = (index: number, step: -1 | 1) => {
		const next = [...heirIds];
		[next[index], next[index + step]] = [next[index + step], next[index]];
		save(next, inheritAfterDays);
	};

	const isCandidate = (member: GuildMember | null): member is GuildMember =>
		member != null && !member.user.bot && member.user.id !== guild.ownerId && !heirIds.includes(member.user.id);
	const candidates = selectOverrideMembers({
		cachedMembers: GuildMembers.getMembers(guildId).filter(isCandidate),
		workerMemberIds: searchIds,
		resolveMember: (userId) => {
			const member = GuildMembers.getMember(guildId, userId);
			return isCandidate(member) ? member : null;
		},
		excludedIds: new Set(heirIds),
		guildId,
		query,
		limit: MEMBER_LIMIT,
	});
	const options: Array<MemberOption> = candidates.map((member) => ({
		value: member.user.id,
		label: getOverrideMemberLabel(member, guildId),
		member,
	}));
	const termOptions: ReadonlyArray<ComboboxOption<number>> = INHERIT_DAYS.map((days) => ({
		value: days,
		label: days === 0 ? i18n._(NEVER) : i18n._(DAYS, {days}),
	}));

	return (
		<SettingsSection
			title={i18n._(TITLE)}
			description={i18n._(isOwner ? OWNER_DESCRIPTION : MEMBER_DESCRIPTION)}
			data-flx="kitsulan.guild.heirs-section"
		>
			<div className={styles.section} data-flx="kitsulan.guild.heirs-section.body">
				{heirIds.length === 0 && <div className={styles.empty}>{i18n._(NO_HEIRS)}</div>}
				<ol className={styles.list}>
					{heirIds.map((userId, index) => {
						const member = GuildMembers.getMember(guildId, userId);
						const user = member?.user ?? Users.getUser(userId);
						const label = member != null ? getOverrideMemberLabel(member, guildId) : (user?.displayName ?? userId);
						return (
							<li key={userId} className={styles.heir} data-flx="kitsulan.guild.heirs-section.heir">
								<span className={styles.position}>{index + 1}</span>
								{user != null && <Avatar user={user} size={24} guildId={guildId} />}
								<span className={styles.name}>{label}</span>
								{isOwner && (
									<span className={styles.actions}>
										<Button
											square={true}
											small={true}
											variant="secondary"
											aria-label={i18n._(MOVE_UP)}
											disabled={index === 0}
											icon={<ArrowUpIcon size={14} />}
											onClick={() => move(index, -1)}
										/>
										<Button
											square={true}
											small={true}
											variant="secondary"
											aria-label={i18n._(MOVE_DOWN)}
											disabled={index === heirIds.length - 1}
											icon={<ArrowDownIcon size={14} />}
											onClick={() => move(index, 1)}
										/>
										<Button
											square={true}
											small={true}
											variant="secondary"
											aria-label={i18n._(REMOVE)}
											icon={<XIcon size={14} />}
											onClick={() =>
												save(
													heirIds.filter((id) => id !== userId),
													inheritAfterDays,
												)
											}
										/>
									</span>
								)}
							</li>
						);
					})}
				</ol>
				{isOwner && heirIds.length < MAX_HEIRS && (
					<Combobox<string | null, MemberOption>
						value={null}
						options={options}
						onChange={(userId) => {
							if (userId == null) return;
							setQuery('');
							save([...heirIds, userId], inheritAfterDays);
						}}
						onInputValueChange={setQuery}
						filterOption={() => true}
						placeholder={i18n._(ADD_HEIR)}
						aria-label={i18n._(ADD_HEIR)}
						renderOption={(option) => (
							<span className={styles.option}>
								<Avatar user={option.member.user} size={24} guildId={guildId} />
								<span className={styles.name}>{option.label}</span>
							</span>
						)}
						data-flx="kitsulan.guild.heirs-section.add"
					/>
				)}
				<CompactComboboxRow<number>
					label={i18n._(AWAY_TERM)}
					value={inheritAfterDays}
					onChange={(days) => save(heirIds, days)}
					disabled={!isOwner}
					options={termOptions}
					isSearchable={false}
					controlWidth="medium"
					dataFlx="kitsulan.guild.heirs-section.term"
					data-flx="kitsulan.guild.heirs-section.term-row"
				/>
				{error !== null && <div className={styles.error}>{error}</div>}
			</div>
		</SettingsSection>
	);
});
