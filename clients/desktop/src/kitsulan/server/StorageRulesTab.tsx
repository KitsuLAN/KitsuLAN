// SPDX-License-Identifier: AGPL-3.0-or-later
// «Сервер → Хранение» (Ш6е, Р245–Р249): правила размещения больших файлов — только администратору
// сервера. Список правил с формой: условия (сообщество, роль или канал, размер) и действия (сколько
// держать на сервере, от скольких людей рой здоров, в квоту ли). Сохраняется весь список с версией,
// как главная (Р113); правка не трогает уже отправленные файлы — их итог лёг снимком.

import Guilds from '@app/features/guild/state/Guilds';
import Channels from '@app/features/channel/state/Channels';
import {Button} from '@app/features/ui/button/Button';
import {homeApi} from '@app/kitsulan/home/HomeStore';
import pageStyles from '@app/kitsulan/page/PageEditor.module.css';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import styles from '@app/kitsulan/server/StorageRulesTab.module.css';
import {create} from '@bufbuild/protobuf';
import {ChannelTypes} from '@fluxer/constants/src/ChannelConstants';
import {
	PlacementBuiltin,
	PlacementKeep,
	type PlacementRule,
	PlacementRuleSchema,
} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useEffect, useState} from 'react';
import {connectErrorText, fieldText} from '@app/kitsulan/ErrorTexts';

const MIB = 1024n * 1024n;

const TITLE = msg({message: 'Storage of large files', comment: 'Heading of the server storage settings tab.'});
const INTRO = msg({
	message:
		'Rules say how long the server keeps a large file and when it lets the copy go to the swarm. One rule applies, the most specific: the server admin, then the channel, the highest role, the community, rules without a place, the default; with a size condition first. Changing rules does not touch files already sent.',
	comment: 'Explanation at the top of the server storage settings tab.',
});
const BUILTIN_DEFAULT = msg({
	message: 'Built-in: for every large file no other rule takes',
	comment: 'Label of the built-in default storage rule; its conditions cannot change.',
});
const BUILTIN_ADMIN = msg({
	message: 'Built-in: files the server admin sends',
	comment: 'Label of the built-in storage rule for the server admin; its conditions cannot change.',
});
const NAME = msg({message: 'Name', comment: 'Field of a storage rule: its name.'});
const COMMUNITY = msg({message: 'Community', comment: 'Condition of a storage rule: the community.'});
const ANY_COMMUNITY = msg({message: 'Any community', comment: 'No community condition in a storage rule.'});
const ROLE = msg({message: 'Sender role', comment: 'Condition of a storage rule: a role of the sender in the community.'});
const ANY_ROLE = msg({message: 'Any role', comment: 'No role condition in a storage rule.'});
const CHANNEL = msg({message: 'Channel', comment: 'Condition of a storage rule: the channel.'});
const ANY_CHANNEL = msg({message: 'Any channel', comment: 'No channel condition in a storage rule.'});
const SIZE_ABOVE = msg({
	message: 'Larger than, MiB (0 — any large file)',
	comment: 'Condition of a storage rule: the file is larger than this many MiB.',
});
const KEEP = msg({message: 'Keep on the server', comment: 'Action of a storage rule: how long the server keeps the file.'});
const KEEP_DAYS = msg({message: 'For some days', comment: 'Storage rule action: keep the file for N days.'});
const KEEP_FOREVER = msg({message: 'Forever (pinned)', comment: 'Storage rule action: keep the file for good.'});
const KEEP_UNTIL_HEALTHY = msg({
	message: 'Until the swarm is healthy',
	comment: 'Storage rule action: let the copy go as soon as enough people seed the file.',
});
const DAYS = msg({message: 'Days', comment: 'Storage rule action: number of days to keep the file.'});
const HEALTHY = msg({
	message: 'The swarm is healthy from, people',
	comment: 'Storage rule action: how many people must seed the file before the server lets its copy go.',
});
const OUTSIDE_QUOTA = msg({
	message: 'Outside the quotas',
	comment: 'Storage rule action: the file does not count against the quotas of the person and the community.',
});
const ADD = msg({message: '+ Add a rule', comment: 'Button: add a storage rule.'});
const REMOVE = msg({message: 'Remove the rule', comment: 'Button: remove a storage rule.'});
const SAVE = msg({message: 'Save', comment: 'Button: save the storage rules.'});
const SAVED = msg({message: 'Saved', comment: 'Shown after the storage rules were saved.'});
const NEW_RULE = msg({message: 'New rule', comment: 'Name of a freshly added storage rule.'});
const LOAD_FAILED = msg({message: 'Could not load the rules', comment: 'Error when the storage rules did not load.'});
const SAVE_FAILED = msg({message: 'Could not save the rules', comment: 'Error when the storage rules did not save.'});

const mib = (bytes: bigint): string => (bytes / MIB).toString();
const id = (value: bigint): string => (value === 0n ? '' : value.toString());

interface RuleEditorProps {
	readonly rule: PlacementRule;
	readonly onChange: (rule: PlacementRule) => void;
	readonly onRemove: () => void;
}

const RuleEditor = observer(({rule, onChange, onRemove}: RuleEditorProps) => {
	const {i18n} = useLingui();
	const set = (patch: Partial<PlacementRule>) => onChange({...rule, ...patch});
	const builtin = rule.builtin !== PlacementBuiltin.UNSPECIFIED;
	const guildId = id(rule.guildId);
	const guilds = Guilds.getGuilds()
		.slice()
		.sort((a, b) => a.name.localeCompare(b.name));
	const roles = guildId === '' ? [] : Guilds.getGuildRoles(guildId).slice().sort((a, b) => b.position - a.position);
	const channels =
		guildId === '' ? [] : Channels.getGuildChannels(guildId).filter((channel) => channel.type === ChannelTypes.GUILD_TEXT);
	return (
		<div className={pageStyles.block}>
			<div className={styles.row}>
				<label className={pageStyles.field}>
					<span className={pageStyles.fieldLabel}>{i18n._(NAME)}</span>
					<input
						className={pageStyles.input}
						value={rule.title}
						maxLength={100}
						onChange={(event) => set({title: event.target.value})}
					/>
				</label>
				{!builtin && (
					<button type="button" className={pageStyles.remove} aria-label={i18n._(REMOVE)} title={i18n._(REMOVE)} onClick={onRemove}>
						×
					</button>
				)}
			</div>
			{builtin ? (
				<p className={pageStyles.hint}>
					{i18n._(rule.builtin === PlacementBuiltin.DEFAULT ? BUILTIN_DEFAULT : BUILTIN_ADMIN)}
				</p>
			) : (
				<div className={styles.grid}>
					<label className={pageStyles.field}>
						<span className={pageStyles.fieldLabel}>{i18n._(COMMUNITY)}</span>
						<select
							className={pageStyles.select}
							value={guildId}
							onChange={(event) =>
								set({guildId: event.target.value === '' ? 0n : BigInt(event.target.value), roleId: 0n, channelId: 0n})
							}
						>
							<option value="">{i18n._(ANY_COMMUNITY)}</option>
							{guilds.map((guild) => (
								<option key={guild.id} value={guild.id}>
									{guild.name}
								</option>
							))}
						</select>
					</label>
					<label className={pageStyles.field}>
						<span className={pageStyles.fieldLabel}>{i18n._(ROLE)}</span>
						<select
							className={pageStyles.select}
							value={id(rule.roleId)}
							disabled={guildId === ''}
							onChange={(event) =>
								set({roleId: event.target.value === '' ? 0n : BigInt(event.target.value), channelId: 0n})
							}
						>
							<option value="">{i18n._(ANY_ROLE)}</option>
							{roles.map((role) => (
								<option key={role.id} value={role.id}>
									{role.name}
								</option>
							))}
						</select>
					</label>
					<label className={pageStyles.field}>
						<span className={pageStyles.fieldLabel}>{i18n._(CHANNEL)}</span>
						<select
							className={pageStyles.select}
							value={id(rule.channelId)}
							disabled={guildId === ''}
							onChange={(event) =>
								set({channelId: event.target.value === '' ? 0n : BigInt(event.target.value), roleId: 0n})
							}
						>
							<option value="">{i18n._(ANY_CHANNEL)}</option>
							{channels.map((channel) => (
								<option key={channel.id} value={channel.id}>
									#{channel.name}
								</option>
							))}
						</select>
					</label>
					<label className={pageStyles.field}>
						<span className={pageStyles.fieldLabel}>{i18n._(SIZE_ABOVE)}</span>
						<input
							className={pageStyles.input}
							type="number"
							min={0}
							value={mib(rule.sizeAboveBytes)}
							onChange={(event) => set({sizeAboveBytes: BigInt(Math.max(0, Number(event.target.value) || 0)) * MIB})}
						/>
					</label>
				</div>
			)}
			<div className={styles.grid}>
				<label className={pageStyles.field}>
					<span className={pageStyles.fieldLabel}>{i18n._(KEEP)}</span>
					<select
						className={pageStyles.select}
						value={rule.keep}
						onChange={(event) => {
							const keep = Number(event.target.value) as PlacementKeep;
							set({keep, keepDays: keep === PlacementKeep.DAYS ? rule.keepDays || 7 : 0});
						}}
					>
						<option value={PlacementKeep.DAYS}>{i18n._(KEEP_DAYS)}</option>
						<option value={PlacementKeep.FOREVER}>{i18n._(KEEP_FOREVER)}</option>
						<option value={PlacementKeep.UNTIL_SWARM_HEALTHY}>{i18n._(KEEP_UNTIL_HEALTHY)}</option>
					</select>
				</label>
				{rule.keep === PlacementKeep.DAYS && (
					<label className={pageStyles.field}>
						<span className={pageStyles.fieldLabel}>{i18n._(DAYS)}</span>
						<input
							className={pageStyles.input}
							type="number"
							min={1}
							max={3650}
							value={rule.keepDays}
							onChange={(event) => set({keepDays: Math.max(0, Number(event.target.value) || 0)})}
						/>
					</label>
				)}
				<label className={pageStyles.field}>
					<span className={pageStyles.fieldLabel}>{i18n._(HEALTHY)}</span>
					<input
						className={pageStyles.input}
						type="number"
						min={1}
						max={10}
						value={rule.healthyPeople}
						onChange={(event) => set({healthyPeople: Math.max(0, Number(event.target.value) || 0)})}
					/>
				</label>
				<label className={pageStyles.check}>
					<input
						type="checkbox"
						checked={rule.outsideQuota || rule.keep === PlacementKeep.FOREVER}
						disabled={rule.keep === PlacementKeep.FOREVER}
						onChange={(event) => set({outsideQuota: event.target.checked})}
					/>
					{i18n._(OUTSIDE_QUOTA)}
				</label>
			</div>
		</div>
	);
});

const StorageRulesTab = observer(() => {
	const {i18n} = useLingui();
	const [rules, setRules] = useState<Array<PlacementRule> | null>(null);
	const [version, setVersion] = useState(0n);
	const [saving, setSaving] = useState(false);
	const [notice, setNotice] = useState<{error: boolean; text: string} | null>(null);

	const load = async () => {
		try {
			const response = await homeApi().instance.getPlacementRules({});
			setRules(response.rules);
			setVersion(response.version);
		} catch (error: unknown) {
			setNotice({error: true, text: kitsulanError(error) ? connectErrorText(error) : i18n._(LOAD_FAILED)});
		}
	};

	useEffect(() => {
		void load();
	}, []);

	if (rules === null) {
		return notice ? <div className={pageStyles.error}>{notice.text}</div> : null;
	}

	const save = async () => {
		setSaving(true);
		setNotice(null);
		try {
			const response = await homeApi().instance.savePlacementRules({rules, expectedVersion: version});
			setRules(response.rules);
			setVersion(response.version);
			setNotice({error: false, text: i18n._(SAVED)});
		} catch (error: unknown) {
			const detail = kitsulanError(error);
			const field = detail?.fieldViolations[0];
			setNotice({
				error: true,
				text: [detail ? connectErrorText(error) : i18n._(SAVE_FAILED), field ? `${field.field}: ${fieldText(field)}` : '']
					.filter(Boolean)
					.join(' — '),
			});
		} finally {
			setSaving(false);
		}
	};

	const add = () =>
		setRules([
			...rules,
			create(PlacementRuleSchema, {
				title: i18n._(NEW_RULE),
				keep: PlacementKeep.DAYS,
				keepDays: 30,
				healthyPeople: 2,
			}),
		]);

	return (
		<div className={pageStyles.editor} data-flx="kitsulan.storage-rules">
			<h2 className={styles.title}>{i18n._(TITLE)}</h2>
			<p className={pageStyles.hint}>{i18n._(INTRO)}</p>
			{rules.map((rule, index) => (
				<RuleEditor
					key={`${rule.ruleId}-${index}`}
					rule={rule}
					onChange={(changed) => setRules(rules.map((r, i) => (i === index ? changed : r)))}
					onRemove={() => setRules(rules.filter((_, i) => i !== index))}
				/>
			))}
			<button type="button" className={pageStyles.addInline} onClick={add}>
				{i18n._(ADD)}
			</button>
			{notice && <div className={notice.error ? pageStyles.error : pageStyles.hint}>{notice.text}</div>}
			<div className={pageStyles.footer}>
				<Button small submitting={saving} onClick={() => void save()}>
					{i18n._(SAVE)}
				</Button>
			</div>
		</div>
	);
});

export default StorageRulesTab;
