// Exercise client validation only. No transport, session or running server.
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
	snowflake: BigInt,
	requireGateway: request => request.gateway,
	KitsulanCapabilities: {guildProfiles: true, moderationExtras: true},
};
const routes = [];
for (const name of ['Channel', 'Direct', 'Account', 'Guild']) {
	const mod = {};
	const source = fs.readFileSync(path.join(src, name + 'Routes.ts'), 'utf8');
	const {outputText} = ts.transpileModule(source, {
		compilerOptions: {module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022},
	});
	const load = new Function('exports', 'require', outputText);
	load(mod, () => deps);
	Object.assign(deps, mod);
	routes.push(...mod[name.toUpperCase() + '_ROUTES']);
}

async function probe() {
	for (const [method, path, body] of [
		['PATCH', '/users/@me', {mention_flags: 1}],
		['PATCH', '/guilds/:guild_id/members/:user_id', {mention_flags: 1}],
		['POST', '/users/@me/channels', {recipients: ['1', '2']}],
		['DELETE', '/channels/:channel_id', {}],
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
