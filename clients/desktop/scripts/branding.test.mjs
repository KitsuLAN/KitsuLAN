// SPDX-License-Identifier: AGPL-3.0-or-later
// Run lingui compile first. Render rare states without signing in or contacting any server.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createRequire} from 'node:module';
import test from 'node:test';
import {setupI18n} from '@lingui/core';
import {transformSync} from 'esbuild';
import {createElement} from 'react';
import {renderToStaticMarkup} from 'react-dom/server';

const require = createRequire(import.meta.url);
const {generateMessageId} = await import(require.resolve('@lingui/message-utils/generateMessageId', {
	paths: [require.resolve('@lingui/core')],
}));
const read = (file) => readFileSync(new URL('../' + file, import.meta.url), 'utf8');
const i18n = setupI18n();
const empty = () => new Set();
const modules = {
	'@phosphor-icons/react': {},
	'@lingui/core': {i18n},
	'@lingui/core/macro': {msg: ({message}) => ({id: generateMessageId(message)})},
	'@lingui/react/macro': {useLingui: () => ({i18n})},
	'@app/features/platform/utils/AppLogger': {Logger: class {}},
	'@app/features/auth/flow/browser_handoff/useBrowserLoginHandoff': {BrowserLoginHandoffStopReason: {UNREACHABLE: 'offline'}},
	'@app/features/theme/variables/ThemeVariableManifest': {THEME_VARIABLE_NAMES: []},
	'@app/features/theme_settings/editor/ThemeVariableInfo': {getFileVariables: empty, getEnabledThemeVariables: empty},
	'@app/features/theme_settings/state/ThemeSettingsState': {missingReferences: [], blockedUrls: [], cssRejected: true},
	'@app/features/theme_settings/state/TrustedSites': {canTrustSites: () => false},
	'@app/features/theme/utils/ThemeCssUtils': {findMissingThemeCssReferences: () => []},
	'mobx-react-lite': {observer: (component) => component},
};

function load(file, expose = '') {
	const source = read(file) + (expose ? '\nexport {' + expose + '};' : '');
	const {code} = transformSync(source, {loader: 'tsx', jsx: 'automatic', format: 'cjs'});
	const mod = {exports: {}};
	const resolve = (id) => modules[id] ?? (id.startsWith('@app/') || id.startsWith('@fluxer/') ? {} : require(id));
	new Function('module', 'require', code)(mod, resolve);
	return mod.exports;
}

modules['@fluxer/constants/src/GatewayConstants'] = load('../packages/constants/src/GatewayConstants.ts');
const voice = load('src/features/voice/engine/MediaEngineFacadeStateMachine.ts');
const stage = load('src/features/voice/engine/media_engine_facade/shared.ts');
const {StoppedWaitingText} = load('src/features/auth/flow/auth_login_core/AuthLoginBrowserStep.tsx', 'StoppedWaitingText');
const {lintCss} = load('src/features/theme_settings/editor/CssLint.ts', 'lintCss');
const {EditorState} = require('@codemirror/state');
const {css} = require('@codemirror/lang-css');

for (const locale of ['ru', 'en-US']) {
	const {messages} = await import('../src/features/i18n/locales/' + locale + '/messages.mjs');
	i18n.load(locale, messages);
	test(locale + ' · CSS, browser approval and unsupported stage', () => {
		i18n.activate(locale);
		const decision = voice.selectMediaEngineGatewayErrorDecision(voice.createMediaEngineFacadeSnapshot(), {
			code: 'STAGE_CLIENT_UNSUPPORTED', connecting: true, connected: false,
		});
		assert.equal(decision.toast, 'stage-client-unsupported');
		const render = (stopReason) => renderToStaticMarkup(createElement(StoppedWaitingText, {
			handoff: {stopReason}, instanceName: 'test.local',
		}));
		const offline = render('offline');
		assert.match(offline, /test\.local/);
		const state = EditorState.create({doc: ':root { --sample: var(--missing-alias); }', extensions: [css()]});
		const diagnostics = lintCss(state).map(d => d.message);
		assert.ok(diagnostics.some(m => m.includes('--missing-alias')));
		assert.ok(diagnostics.some(m => m.includes('CSS') && !m.includes('--missing-alias')));
		for (const text of [offline, render('timeout'), i18n._(stage.STAGE_CLIENT_UNSUPPORTED_DESCRIPTOR), ...diagnostics]) {
			assert.match(text, /KitsuLAN/);
			assert.doesNotMatch(text, /Fluxer|\{instanceName\}|\{name\}/);
			assert.equal(/[а-яё]/i.test(text), locale === 'ru');
		}
	});
}

test('instance selection and content settings keep local controls without upstream-only actions', () => {
	const picker = read('src/features/auth/flow/instance_selector/InstancePickerRows.tsx');
	assert.match(picker, /onClick=\{onAddInstance\}/);
	assert.match(picker, /onSelectInstance\(instance\)/);
	assert.doesNotMatch(picker, /onSelectOfficial|select-official/);
	assert.doesNotMatch(read('src/features/auth/flow/InstanceSelector.tsx'), /officialMarketingOrigin/);
	const tab = read('src/features/user/components/modals/tabs/privacy_safety_tab/SensitiveContentTab.tsx');
	assert.match(tab, /NSFW_CHANNELS_DESCRIPTION/);
	assert.match(tab, /isMatureContentAllowed/);
	assert.doesNotMatch(tab, /AgeRangeSection/);
	assert.doesNotMatch(read('src/features/app/constants/Endpoints.ts'), /USER_AGE_RANGE/);
});

test('browser approval distinguishes unavailable transport from rejected codes', () => {
	const endpoint = '@app/features/platform/types/EndpointError';
	const {HttpError} = load('src/features/platform/types/EndpointError.ts');
	modules[endpoint] = {HttpError};
	const {isHandoffRejection} = load('src/features/auth/flow/browser_handoff/HandoffErrorMessages.ts');
	for (const status of [0, 400, 403, 408, 429, 500, 502, 503, 504]) {
		const rejected = [400, 403, 429].includes(status);
		assert.equal(isHandoffRejection(new HttpError({method: 'POST', path: '/status', status})), rejected);
		assert.equal(isHandoffRejection(new Error('Request failed with HTTP ' + status)), rejected);
	}
	assert.equal(isHandoffRejection(new TypeError('Failed to fetch')), false);
});
