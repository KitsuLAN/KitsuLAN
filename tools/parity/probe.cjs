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
	load(mod, () => imports);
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

async function probe() {
	const close = routes.find(r => r.method === 'DELETE' && r.path === '/channels/:channel_id');
	const calls = [];
	await close.handler({
		params: {channel_id: '42'}, gateway: {guildOf: () => 0n},
		api: {direct: {closeDirectChannel: input => calls.push(input)}},
	});
	assert.deepEqual(calls, [{channelId: 42n}]);
	console.log('Close DM RPC OK');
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
