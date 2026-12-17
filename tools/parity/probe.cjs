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

async function probe() {
	const close = routes.find(r => r.method === 'DELETE' && r.path === '/channels/:channel_id');
	const calls = [];
	await close.handler({
		params: {channel_id: '42'}, gateway: {guildOf: () => 0n},
		api: {direct: {closeDirectChannel: input => calls.push(input)}},
	});
	assert.deepEqual(calls, [{channelId: 42n}]);
	console.log('Close DM RPC OK');
	await checkNotifications();
	await checkPreferences();
	for (const [method, path, body] of [
		['POST', '/users/@me/channels', {recipients: ['1', '2']}],
	]) {
		const {handler} = routes.find(r => r.path === path && r.method === method);
		try {
			await handler({
				method, path, body, params: {user_id: '@me', channel_id: '1', guild_id: '4'},
				gateway: {guildOf: () => 0n}, api: {direct: {}},
			});
			console.log(method, path, 'returned without RPC');
		} catch (error) {
			if (!error.status) throw error;
			console.log(method, path, error.status, error.message);
		}
	}
}
probe().catch(error => {
	console.error(error);
	process.exitCode = 1;
});
