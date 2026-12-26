// Exercise client validation only. No transport, session or running server.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const src = path.resolve(__dirname, '../../clients/desktop/src/kitsulan/rest');
const ts = require('../../clients/node_modules/typescript');

const deps = {
	GuildVerificationLevel: {}, VerificationLevel: {},
	ProfileImageKind: {}, GuildFeatures: {}, JoinSourceTypes: {}, MemberJoinSource: {},
	ClientKind: {}, ChannelTypes: {}, ChannelKind: {}, APIErrorCodes: {},
	route: (method, path, handler) => ({method, path, handler}),
	fluxerError: (method, path, status, code, message) => Object.assign(new Error(message), {status}),
	snowflake: value => BigInt(value ?? 0),
	MessageReferenceTypes: {FORWARD: 1},
	ticketsFor: async () => {},
	wireMessage: message => message,
	mutate: async (_req, name, _schema, message) => {
		assert.equal(name, 'sendMessage');
		return {message};
	},
	requireGateway: request => request.gateway,
	KitsulanCapabilities: {guildProfiles: true, moderationExtras: true},
};
function loadModule(file, imports) {
	const mod = {};
	const source = fs.readFileSync(path.resolve(src, file), 'utf8');
	const {outputText} = ts.transpileModule(source, {
		compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022},
	});
	const load = new Function('exports', 'require', outputText);
	load(mod, typeof imports === 'function' ? imports : () => imports);
	return mod;
}

const constants = loadModule('../../../../packages/constants/src/UserConstants.ts', {PREMIUM_PROFILE_BADGE_KINDS: []});
Object.assign(deps, constants, {
	imageField: () => undefined,
	selfUpdate: user => user,
	ownProfile: () => ({}),
	guildMember: member => member,
	unknownUser: () => ({}),
	id: String,
});
const routes = [];
for (const name of ['Channel', 'Direct', 'Account', 'Guild', 'Message']) {
	const mod = loadModule(name + 'Routes.ts', deps);
	Object.assign(deps, mod);
	routes.push(...mod[name.toUpperCase() + '_ROUTES']);
}

async function checkPreferences() {
	const account = '/users/@me';
	const membership = '/guilds/:guild_id/members/:user_id';
	for (const path of [account, membership]) {
		const {handler} = routes.find(r => r.method === 'PATCH' && r.path === path);
		const calls = [];
		const request = {
			method: 'PATCH', path, params: {user_id: '@me', guild_id: '4'},
			gateway: {translateContext: () => ({selfId: 7n, user: () => undefined})},
			api: path === account
				? {identity: {updateProfile: async user => { calls.push(user); return {user}; }}}
				: {guild: {updateMember: async member => { calls.push(member); return {member}; }}},
		};
		const patch = mention_flags => handler({...request, body: {mention_flags}});
		for (const flags of [1, 2, 5, 6, 0]) {
			await patch(flags);
			const rpc = calls.pop();
			assert.equal(rpc.mentionFlags, flags);
			if (path === membership) {
				assert.equal(rpc.userId, 7n);
				assert.equal(rpc.guildId, 4n);
				assert.equal(rpc.profile, undefined);
			}
		}
		for (const invalid of [-1, 3, 4, 7, 8, 1.5, '1', null]) {
			await assert.rejects(patch(invalid), {status: 400});
		}
		assert.equal(calls.length, 0);
		console.log('PATCH', path, 'validated and passed to RPC');
	}

	let globalFlags, memberFlags;
	const utils = loadModule('../../features/notification/utils/MentionReplyPreferenceUtils.ts', {
		...constants,
		__esModule: true,
		default: {
			getMember: () => ({mentionFlags: memberFlags}),
			getUser: () => ({mentionFlags: globalFlags}),
		},
	});
	const params = {authorId: '7', guildId: '4', isOwnMessage: false};
	const choices = [0, 1, 2, 5, 6];
	for (globalFlags of choices) for (memberFlags of choices) for (const fallbackMention of [true, false]) {
		const flags = memberFlags || globalFlags;
		const expected = flags === 0 ? fallbackMention : flags === 1 || flags === 5;
		assert.equal(utils.getDefaultReplyMention({...params, fallbackMention}), expected);
		assert.equal(utils.getDefaultReplyMention({...params, guildId: null}), false);
		assert.equal(utils.getDefaultReplyMention({...params, isOwnMessage: true}), false);
		assert.equal(utils.getReplyMentionPreferenceConflict(expected, flags), null);
		assert.equal(utils.getReplyMentionPreferenceConflict(!expected, flags),
			flags === 1 ? 'prefers_mention' : flags === 2 ? 'prefers_no_mention' : null);
	}
	const send = routes.find(r => r.method === 'POST' && r.path === '/channels/:channel_id/messages');
	for (const replied_user of [true, false, undefined]) {
		const message = await send.handler({
			params: {channel_id: '1'},
			gateway: {guildOf: () => 4n, translateContext: () => ({}), outgoingNonce: () => 2n},
			body: {content: 'Reply', message_reference: {message_id: '9'}, allowed_mentions: {replied_user}},
		});
		assert.equal(message.replyToId, 9n);
		assert.equal(message.mentionReplyAuthor, replied_user === true);
	}
	console.log('Reply defaults, overrides, warnings and sending OK');
}

async function checkNotifications() {
	const {MessageNotifications: levels} = loadModule('../../../../packages/constants/src/NotificationConstants.ts', {});
	const {ALL_MESSAGES: all, ONLY_MENTIONS: mentions, NO_MESSAGES: never, INHERIT: inherit} = levels;
	const ME = '@me';
	const api = {...deps, ME, MessageNotifications: levels,
		ChannelOverrideFlags: {NEW_FORUM_THREADS_OFF: 1 << 13},
		NotificationLevel: {UNSPECIFIED: 0, ALL: 1, MENTIONS: 2, NONE: 3}};
	const settings = loadModule('../gateway/translate/Settings.ts', api);
	const rows = new Map();
	const gateway = {
		guildOf: id => id === 8n ? 0n : id === 9n ? undefined : 4n,
		translateContext: () => ({notifications: guild => [...rows.values()].filter(r => r.guildId === guild)}),
		notificationSettingsObserved: row => rows.set(row.channelId, row),
	};
	const {NOTIFICATION_ROUTES: [route]} = loadModule('NotificationRoutes.ts', {
		...api, ...settings,
		mutate: async (_r, name, _schema, row) => {
			assert.equal(name, 'setNotificationSettings');
			return {applied: true, settings: row};
		},
	});
	const patch = (body, guild_id = '4') => route.handler({...route, gateway, params: {guild_id}, body});
	const channel = {id: '6', parentId: '5', guildId: '4', type: 0, isThread: () => false};
	const dm = {id: '8', type: 1, isThread: () => false};
	const advanced = {unreadBadgeCustomizationEnabled: true};
	const mocks = {
		AdvancedSettings: advanced, Initialization: {}, Channels: {getChannel: id => id === '6' ? channel : dm},
		Guilds: {getGuild: () => ({effectiveMessageNotifications: mentions})},
		isEqual: require('node:util').isDeepStrictEqual,
	};
	const mobx = require('../../clients/desktop/node_modules/mobx');
	const imports = name => ({
		...api, ...mobx, __esModule: true, Logger: class {}, ReadStateAckQueue: class {}, default: mocks[path.basename(name)],
	});
	const store = loadModule('../../features/user/state/UserGuildSettings.ts', imports).default;
	mocks.UserGuildSettings = store;
	const reads = loadModule('../../features/read_state/state/ReadStates.ts', imports).default;
	const raw = {mentionCount: 2, unreadCount: 3, supportsMentions: () => true,
		canBeUnread: () => true, hasUnread() {return this.unreadCount > 0;}};
	reads.getIfExists = () => raw;
	const category = {channel_id: '5', message_notifications: mentions, unread_badges: never};
	for (const value of [never, mentions, all, null, inherit]) {
		const row = await patch({unread_badges: value, message_notifications: never,
			channel_overrides: [category, {channel_id: '6', unread_badges: value, message_notifications: all}]});
		store.handleUserGuildSettingsUpdate(row);
		const expected = value === inherit ? null : value;
		assert.equal(row.unread_badges, expected);
		assert.equal(store.getChannelUnreadBadgesLevel('4', '6'), expected);
		assert.equal(store.resolvedUnreadBadgesLevel(channel), expected ?? never);
		assert.equal(store.resolveEffectiveMessageNotifications(channel), all);
		assert.equal(reads.getVisibleMentionCount('6'), (expected ?? never) === never ? 0 : 2);
		assert.equal(reads.getUnreadCount('6'), 3);
	}
	store.handleUserGuildSettingsUpdate(await patch({channel_overrides: [{...category, muted: true}]}));
	assert.equal(store.resolveEffectiveMessageNotifications(channel), mentions);
	assert.equal(store.resolvesToNoMessages(channel), true);
	store.handleUserGuildSettingsUpdate(await patch({channel_overrides: null, message_notifications: inherit}));
	assert.equal(store.getChannelOverride('4', '6'), undefined);
	assert.equal(store.getChannelOverride('4', '5'), undefined);
	assert.equal(store.resolveEffectiveMessageNotifications(channel), mentions);
	assert.equal(store.resolvesToNoMessages(channel), false);
	assert.equal(reads.getVisibleMentionCount('6'), 2);
	const flags = api.ChannelOverrideFlags.NEW_FORUM_THREADS_OFF;
	const forum = await patch({channel_overrides: [{channel_id: '6', flags, unread_badges: never}]});
	assert.equal(forum.channel_overrides.find(r => r.channel_id === '6').flags, flags);
	await patch({channel_overrides: [{channel_id: '6', flags: 0}]});
	assert.equal(rows.get(6n).hideNewPosts, false);
	// A settings update for an open DM must not reset a hidden DM.
	rows.set(9n, {...rows.get(6n), guildId: 0n, channelId: 9n, unreadBadges: 3});
	store.handleUserGuildSettingsUpdate(await patch({channel_overrides: [{channel_id: '8', unread_badges: never}]}, ME));
	assert.equal(rows.get(9n).unreadBadges, 3);
	assert.equal(reads.getPrivateChannelMentionCount('8'), 0);
	assert.equal(reads.hasUnreadPrivateChannel('8'), false);
	assert.equal(reads.getMentionCount('8'), 2);
	advanced.unreadBadgeCustomizationEnabled = false;
	assert.equal(reads.getPrivateChannelMentionCount('8'), 2);
	advanced.unreadBadgeCustomizationEnabled = true;
	raw.mentionCount = raw.unreadCount = 0;
	store.handleUserGuildSettingsUpdate(await patch({channel_overrides: null}, ME));
	assert.equal(reads.hasUnreadPrivateChannel('8'), false);
	assert.equal(reads.getPrivateChannelMentionCount('8'), 0);
	await assert.rejects(patch({unread_badges: 99}), err => err.status === 400);
	console.log('Notification inheritance, category mute, badge overrides, DM counts and reset OK');
}

async function checkBridgeActions() {
	const calls = [];
	const files = [{id: '100', content_hash: 'ab'}, {id: '101', content_hash: 'cd'}];
	const local = {
		...deps,
		ChannelOverwriteTypes: {MEMBER: 1}, OverwriteTarget: {MEMBER: 2, ROLE: 1},
		corePermissions: BigInt, guildChannel: channel => channel,
		MessageAttachmentFlags: {IS_SPOILER: 1},
		knownMessage: () => ({content: 'text', attachments: files}),
		bytesOfHex: hex => Buffer.from(hex, 'hex'),
		mutate: async (_req, name, _schema, message) => {
			calls.push({name, message});
			return {message};
		},
	};
	const handlers = [
		...loadModule('MessageRoutes.ts', local).MESSAGE_ROUTES,
		...loadModule('ChannelRoutes.ts', local).CHANNEL_ROUTES,
	];
	const get = (method, path) => handlers.find(r => r.method === method && r.path === path).handler;
	const gateway = {
		guildOf: id => id === 102n ? undefined : id === 101n ? 4n : 0n,
		translateContext: () => ({
			thread: () => undefined, directGroup: id => id === 103n ? {} : undefined,
			channel: id => id === 42n ? {guildId: 4n, channelId: id, parentId: 8n, kind: 1}
				: {overwrites: [{target: 1, targetId: 7n, allow: 4n, deny: 0n}]},
		}),
	};
	const batches = [];
	const preload = get('POST', '/users/@me/preload-messages');
	const preview = channels => preload({
		body: {channels}, gateway,
		api: {message: {getHistories: async ({requests}) => {
			batches.push(requests.length);
			return {channels: requests.map(({channelId, limit}) => {
				assert.equal(limit, 1);
				if (channelId === 2n) return {result: {case: 'error'}};
				const messages = channelId === 3n ? [] : [{channelId}];
				return {result: {case: 'page', value: {messages}}};
			})};
		}}},
	});
	const ids = Array.from({length: 100}, (_, i) => String(i + 1));
	const result = await preview(ids);
	assert.deepEqual(batches, [25, 25, 25, 25]);
	assert.equal(Object.keys(result).length, 98);
	assert.equal(result['100'].channelId, 100n);
	assert.deepEqual(await preview(['1', '1', '101', '102', '103']), {'1': {channelId: 1n}, '103': {channelId: 103n}});
	await assert.rejects(preview([...ids, '101']), {status: 400});

	const params = {channel_id: '42', message_id: '100', guild_id: '4'};
	const edit = attachments => get('PATCH', '/channels/:channel_id/messages/:message_id')({
		gateway, params, body: {content: 'text', attachments},
	});
	await edit([{id: '100'}, {id: '101'}]);
	assert.equal(calls.length, 0);
	await assert.rejects(edit([{id: '100', description: 'changed'}, {id: '200'}]), {status: 501});
	await assert.rejects(edit([{id: '100', upload_filename: 'new'}]), {status: 501});
	assert.equal(calls.length, 0);
	await edit([{id: '101', description: 'alt', flags: 1}]);
	assert.deepEqual(calls.map(c => [c.name, c.message.index]), [['editAttachment', 1], ['deleteAttachment', 0]]);
	assert.equal(calls[0].message.spoiler, true);
	assert.equal(calls[0].message.description, 'alt');

	const guild = {
		replacePermissionOverwrites: async input => {calls.push(input); return {};},
		reorderChannels: async input => {calls.push(input);},
	};
	const sync = allow => get('PATCH', '/channels/:channel_id')({
		params, gateway, api: {guild}, body: {permission_overwrites: [{id: '7', type: 0, allow, deny: '0'}]},
	});
	await sync('4');
	assert.deepEqual(calls.pop(), {guildId: 4n, channelId: 42n, overwrites: []});
	await sync('8');
	assert.equal(calls.pop().overwrites[0].allow, 8n);
	const move = lock_permissions => get('PATCH', '/guilds/:guild_id/channels')({
		params, gateway, api: {guild}, body: [{id: '42', parent_id: '9', preceding_sibling_id: null, lock_permissions}],
	});
	await move(false);
	assert.deepEqual(calls.pop().placements, [{channelId: 42n, parentId: 9n, afterId: 0n}]);
	await assert.rejects(move(true), {status: 501});
	console.log('DM previews, attachment edits, permission sync and moves OK');
}

async function checkEntry() {
	const calls = [];
	const mocks = {
		Logger: class {}, HttpError: class extends Error {},
		Endpoints: {AUTH_HANDOFF_STATUS: code => '/auth/handoff/' + code + '/status'},
		instanceRequest: async request => {
			calls.push(request);
			throw Object.assign(new mocks.HttpError(), {status: 404});
		},
		KitsulanCapabilities: {usernameLookup: false},
		useMemo: fn => fn(),
		useDebouncedAsyncResource: request => assert.equal(request, null),
	};
	const auth = loadModule('../../features/auth/commands/AuthenticationCommands.ts', mocks);
	await assert.rejects(auth.pollDesktopHandoffStatus('test', null, {}), /secret/);
	assert.equal(calls.length, 0);
	await assert.rejects(auth.pollDesktopHandoffStatus('test', 'proof', {}), {status: 404});
	assert.deepEqual(calls.map(r => [r.method, r.body]), [['POST', {poll_secret: 'proof'}]]);
	const form = loadModule('../../features/auth/hooks/useUsernameAvailability.ts', mocks);
	assert.equal(form.useUsernameAvailability({}, 'sample', true), 'idle');
	console.log('Handoff requires secret, no GET fallback or username lookup OK');
}

async function probe() {
	await checkEntry();
	await checkBridgeActions();
	const close = routes.find(r => r.method === 'DELETE' && r.path === '/channels/:channel_id');
	const calls = [];
	await close.handler({
		params: {channel_id: '42'}, gateway: {guildOf: () => 0n, translateContext: () => ({directGroup: () => undefined})},
		api: {direct: {closeDirectChannel: input => calls.push(input)}},
	});
	assert.deepEqual(calls, [{channelId: 42n}]);
	console.log('Close DM RPC OK');
	await checkNotifications();
	await checkPreferences();
	await checkCommunicationPrivacy();
	await checkProfilePrivacy();
	await checkVoiceActivity();
	const create = routes.find(r => r.method === 'POST' && r.path === '/users/@me/channels');
	await assert.rejects(create.handler({body: {recipients: []}}), {status: 400});
	const group = {
		channelId: 42n, ownerId: 7n, name: 'Team', fullHistory: false, iconWebp: new Uint8Array([1, 2, 3]),
		members: [7n, 1n, 2n].map(userId => ({userId})),
	};
	const changes = [];
	const groupDeps = new Proxy({
		...deps, ChannelTypes: {GROUP_DM: 3}, userCard: member => ({id: String(member.userId)}),
	}, {get: (obj, key) => obj[key] ?? {}});
	deps.directGroup = loadModule('../gateway/translate/Guild.ts', groupDeps).directGroup;
	const request = {
		gateway: {translateContext: () => ({selfId: 7n, directGroup: () => group})},
		api: {direct: {
			createDirectGroup: input => {
				assert.deepEqual(input.userIds, [1n, 2n]);
				return {group};
			},
			changeDirectGroup: input => {
				assert.equal(input.channelId, 42n);
				changes.push(input.change);
				return {group};
			},
		}},
		params: {channel_id: '42', user_id: '2'},
	};
	assert.deepEqual(await create.handler({...request, body: {recipients: ['1', '2']}}), {
		id: '42', owner_id: '7', name: 'Team', type: 3, group_full_history: false, icon: 'data:image/webp;base64,AQID',
		recipients: [{id: '1'}, {id: '2'}],
	});
	const apply = (method, suffix, body) => routes.find(r =>
		r.method === method && r.path === '/channels/:channel_id' + suffix).handler({...request, body});
	await apply('PUT', '/recipients', {recipients: ['3', '4']});
	await apply('DELETE', '/recipients/:user_id');
	await apply('PATCH', '', {name: null, group_full_history: false, icon: null});
	await apply('PATCH', '', {owner_id: '1'});
	await apply('DELETE', '');
	assert.deepEqual(changes, [
		{case: 'addUsers', value: {userIds: [3n, 4n]}},
		{case: 'removeUser', value: 2n},
		{case: 'settings', value: {name: '', fullHistory: false, iconWebp: new Uint8Array()}},
		{case: 'transferOwner', value: 1n},
		{case: 'leave', value: true},
	]);
	const search = loadModule('../../features/channel/state/ChannelSearch.ts', {
		AccountScopedWork: {registerCancellation() {}},
		makeAutoObservable() {},
		createSearchMachineSnapshot: () => ({}),
		transitionSearchMachineSnapshot: () => { throw new Error('stale search response applied'); },
	}).default;
	const old = search.getContext('42');
	const other = search.getContext('43');
	const globalSearch = search.getContext('44');
	globalSearch.scope = 'all_dms';
	const previous = search.getContext('45');
	previous.lastSearchScope = 'all';
	search.forgetGroup('42');
	const fresh = search.getContext('42');
	assert.notEqual(fresh, old);
	assert.equal(search.getContext('43'), other);
	assert.notEqual(search.getContext('44'), globalSearch);
	assert.notEqual(search.getContext('45'), previous);
	search.sendMachineEvent('42', old, {type: 'channelSearch.loading'}, '', [], null);
	assert.equal(search.getContext('42'), fresh);
	console.log('Group DM membership, history and search cache invalidation OK');
}
probe().catch(error => {
	console.error(error);
	process.exitCode = 1;
});

async function checkCommunicationPrivacy() {
	const {SETTINGS_ROUTES} = loadModule('SettingsRoutes.ts', {
		...deps, StatusChoice: {}, deviceLocale: () => 'ru', accountSettings: settings => settings,
		mutate: async (_req, name, _schema, settings) => {
			assert.equal(name, 'setUserSettings');
			return {settings, applied: true};
		},
	});
	const patch = SETTINGS_ROUTES.find(r => r.method === 'PATCH').handler;
	for (const value of [false, true]) {
		assert.equal((await patch({body: {default_share_voice_activity: value}})).defaultShareVoiceActivity, value);
	}
	for (const profile_privacy of [0, 1, 2]) {
		assert.equal((await patch({body: {profile_privacy}})).profilePrivacy, profile_privacy);
	}
	for (const profile_privacy of [3, -1, null, '1']) {
		await assert.rejects(patch({body: {profile_privacy}}), {status: 400});
	}
	const result = await patch({body: {incoming_call_flags: 40, group_dm_add_permission_flags: 3}});
	assert.equal(result.incomingCallFlags, 40);
	assert.equal(result.groupDmAddPermissionFlags, 3);
	for (const body of [{incoming_call_flags: 32}, {group_dm_add_permission_flags: 40}]) {
		await assert.rejects(patch({body}), {status: 400});
	}
	const {Message} = loadModule('../../features/messaging/models/MessagingMessage.ts', {
		__esModule: true,
		default: {
			isBlocked: () => false, getUser: id => ({id, toJSON: () => ({id})}),
			hydrateMessageReactions() {}, getMessageReactions: () => [],
		},
		LRUMap: class extends Map { constructor() { super(); } }, MessageStates: {SENT: 0}, extractEmbeddableCodeLinkContent: () => '',
		findThemes: () => [], findInvites: () => [],
	});
	const callInfo = {participants: ['8'], ended_timestamp: '2026-12-26T14:39:00.000Z'};
	const message = new Message({
		id: '123', channel_id: '43', author: {id: '8'}, timestamp: '2026-12-26T14:33:00.000Z',
		content: '', call: callInfo,
	}, {skipUserCache: true});
	assert.deepEqual(message.toJSON().call, callInfo);
	assert.deepEqual(message.withUpdates({blocked: true}).toJSON().call, callInfo);
	const {CALL_ROUTES} = loadModule('CallRoutes.ts', deps);
	const check = CALL_ROUTES.find(r => r.method === 'GET').handler;
	for (const ringable of [true, false]) {
		const response = await check({
			params: {channel_id: '42'},
			gateway: {translateContext: () => ({directChannel: () => ({canSend: !ringable})})},
			api: {direct: {checkDirectCall: ({channelId}) => {
				assert.equal(channelId, 42n);
				return {ringable};
			}}},
		});
		assert.deepEqual(response, {ringable});
	}
	const requests = [];
	const groupRequest = {
		params: {channel_id: '43'},
		gateway: {translateContext: () => ({directChannel: () => undefined, directGroup: id => id === 43n})},
		api: {direct: {checkDirectCall: () => ({ringable: true}), ringDirectCall: req => requests.push(req)}},
	};
	assert.deepEqual(await check(groupRequest), {ringable: true});
	const start = CALL_ROUTES.find(r => r.method === 'POST').handler;
	await start({...groupRequest, body: {recipients: ['8', '9']}});
	await start({...groupRequest, body: {recipients: []}});
	assert.deepEqual(requests, [{channelId: 43n, userIds: [8n, 9n]}]);
	const {resolveIncomingRingCommand} = loadModule('../../features/voice/components/IncomingCallManagerStateMachine.ts', {
		...deps, assign: fn => fn, setup: () => ({createMachine: () => ({})}),
	});
	const ring = {shouldPlayIncomingRing: true, ringSoundEnabled: true, ringActive: false};
	for (const flags of [1, 2, 3, 4, 8]) {
		assert.equal(resolveIncomingRingCommand({...ring, flags}), 'start');
		assert.equal(resolveIncomingRingCommand({...ring, flags: flags | 32}), 'none');
		assert.equal(resolveIncomingRingCommand({...ring, flags: flags | 32, ringActive: true}), 'stop');
	}
	console.log('Call eligibility, group privacy and silent ringing OK');
}

async function checkProfilePrivacy() {
	const {ACCOUNT_ROUTES} = loadModule('AccountRoutes.ts', {
		...deps, userCard: user => ({id: String(user.userId)}), userBanner: user => user?.bannerBlake3 ?? null,
		hex: String, previewBadges: () => ({profile_badges: []}), profileConnection: x => x,
	});
	const route = ACCOUNT_ROUTES.find(r => r.path === '/users/:user_id/profile');
	const gateway = {translateContext: () => ({
		selfId: 7n, user: () => ({userId: 9n, bannerBlake3: 'old'}),
		member: () => ({bannerBlake3: 'old-local'}),
	})};
	const read = getUserProfile => route.handler({
		gateway, params: {user_id: '9'}, query: new URLSearchParams('guild_id=1'), api: {identity: {getUserProfile}},
	});
	const full = await read(async () => ({
		user: {bannerBlake3: 'new'}, guildProfile: {bannerBlake3: 'new-local'},
		profileLimited: false, mutualFriends: [], mutualGuilds: [{guildId: 7n, nickname: "Fox"}], connections: [],
	}));
	assert.deepEqual(full.mutual_guilds, [{id: '7', nick: 'Fox'}]);
	assert.equal(full.user_profile.banner, 'new');
	assert.equal(full.guild_member_profile.banner, 'new-local');
	for (const request of [
		async () => ({profileLimited: true, mutualFriends: [], mutualGuilds: [{guildId: 7n, nickname: "Fox"}], connections: []}),
		async () => {throw new Error('offline');},
	]) {
		const limited = await read(request);
		assert.equal(limited.profile_limited, true);
		assert.equal(limited.user_profile.banner, null);
		assert.equal(limited.guild_member_profile, undefined);
		assert.deepEqual(limited.connected_accounts, []);
	}
	console.log('Profile privacy and stale banners OK');
}

async function checkVoiceActivity() {
	const {RELATIONSHIP_ROUTES} = loadModule('RelationshipRoutes.ts', deps);
	const patch = RELATIONSHIP_ROUTES.find(r => r.method === 'PATCH').handler;
	for (const value of [false, true, null]) {
		let sent;
		await patch({params: {user_id: '42'}, body: {share_voice_activity: value},
			api: {relationship: {changeFriendship: req => {sent = req;}}}});
		assert.deepEqual(sent.target, {case: 'userId', value: 42n});
		assert.deepEqual(sent.action, value === null
			? {case: 'inheritVoiceActivity', value: true} : {case: 'shareVoiceActivity', value});
	}
	let permissions = 3;
	const friends = {a: true, b: false};
	const states = {room: {one: {user_id: 'a', channel_id: 'room'}, two: {user_id: 'b', channel_id: 'room'},
		three: {user_id: 'stranger', channel_id: 'room'}}};
	const {useUserVoiceActivities: read} = loadModule('../../features/voice/hooks/useUserVoiceActivities.ts', {
		...deps, __esModule: true, ME: '@me', Permissions: {VIEW_CHANNEL: 1, CONNECT: 2}, useVoiceRuntimeVersion() {},
		default: {
			getCurrentUser: () => ({id: 'self'}), getUser: id => ({id}),
			getAllVoiceStates: () => ({'@me': states, guild: states}),
			getGuild: id => ({id}), getChannel: () => ({guildId: 'guild'}),
			can: mask => (mask & permissions) === mask,
			getRelationship: id => id in friends ? {type: deps.RelationshipTypes.FRIEND, friendSharesVoiceActivity: friends[id]} : undefined,
		},
	});
	assert.deepEqual(read().map(a => a.participantUserIds), [['a']]);
	assert.equal(read('b').length, 0);
	assert.equal(read('stranger').length, 0);
	friends.a = false;
	assert.equal(read().length, 0);
	friends.b = true;
	assert.equal(read('b').length, 1);
	for (permissions of [1, 2, 0]) assert.equal(read().length, 0);
	permissions = 3;
	delete friends.b;
	assert.equal(read().length, 0);
	console.log('Voice activity privacy OK');
}
