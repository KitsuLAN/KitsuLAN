// SPDX-License-Identifier: AGPL-3.0-or-later
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {transformSync} from 'esbuild';

function load(file, dependencies) {
	const source = readFileSync(new URL('../src/' + file, import.meta.url), 'utf8');
	const {code} = transformSync(source, {loader: 'tsx', jsx: 'automatic', format: 'cjs'});
	const mod = {exports: {}};
	new Function('module', 'require', code)(mod, (path) => dependencies[path.split('/').pop()] ?? {});
	return mod.exports;
}

function instance() {
	const users = {
		trustedDomains: [],
		trustAllDomains: () => users.trustedDomains.includes('*'),
		saveSettings: ({trustedDomains}) => { users.trustedDomains = trustedDomains; },
	};
	const domain = load('features/trusted_domain/state/TrustedDomain.ts', {
		mobx: {makeAutoObservable() {}},
		RuntimeConfig: {
			apiPublicEndpoint: 'https://api.chat.example/api',
			appPublic: {branding: {trusted_domains: ['*.partner.example', '*']}},
		},
		UserSettings: users,
	}).default;
	const opened = [];
	const warned = [];
	const links = load('features/messaging/utils/ExternalLinkUtils.tsx', {
		TrustedDomain: domain,
		DesktopLocalResourceTarget: {unwrapDesktopLocalResourceURL: (url) => url},
		NativeUtils: {openExternalUrl: (url) => opened.push(url)},
		ModalCommands: {modal: (render) => render(), push: (dialog) => warned.push(dialog.url)},
		'jsx-runtime': {jsx: (_, props) => props},
	});
	return {domain, open: links.openExternalUrlWithWarning, opened, warned};
}

test('external links require confirmation, including upstream domains', () => {
	const {open, opened, warned} = instance();
	for (const host of ['fluxer.com', 'canary.fluxer.com', 'fluxer.app', 'cdn.fluxer.app', 'fluxer.dev',
		'fluxer.gg', 'fluxer.gift', 'fluxerstatus.com', 'weblate.fluxer.tools', 'notpartner.example']) {
		const url = 'https://' + host + '/download';
		open(url);
		assert.equal(warned.at(-1), url);
	}
	assert.deepEqual(opened, []);
});

test('instance endpoints and explicit wildcard trust keep working', () => {
	const {domain} = instance();
	assert.equal(domain.isTrustedDomain('API.CHAT.EXAMPLE.'), true);
	assert.equal(domain.isTrustedDomain('sub.api.chat.example'), false);
	assert.equal(domain.isTrustedDomain('partner.example'), true);
	assert.equal(domain.isTrustedDomain('a.partner.example'), true);
	assert.equal(domain.isTrustedDomain('other.example'), false);
});

test('account trust and revocation are independent of built-in defaults', async () => {
	const {domain, open, opened, warned} = instance();
	const url = 'https://fluxer.com/';
	await domain.addTrustedDomain('fluxer.com');
	open(url);
	assert.deepEqual(opened, [url]);
	assert.equal(domain.isTrustedDomain('sub.fluxer.com'), false);
	await domain.clearAllTrustedDomains();
	open(url);
	assert.deepEqual(warned, [url]);
	await domain.setTrustAllDomains(true);
	assert.equal(domain.isTrustedDomain('example.org'), true);
	await domain.setTrustAllDomains(false);
	assert.equal(domain.isTrustedDomain('example.org'), false);
});

test('no installer is offered without a KitsuLAN release URL', () => {
	const {KitsulanCapabilities} = load('kitsulan/Capabilities.ts', {});
	assert.equal(KitsulanCapabilities.appDownloads, false);
	const {shouldShowDesktopDownloadCta} = load('features/voice/utils/ScreenShareEnvironment.ts', {
		Capabilities: {KitsulanCapabilities},
	});
	assert.equal(shouldShowDesktopDownloadCta('web'), false);
});

test('messaging help needs no account details or mail client', () => {
	let dialog;
	const {openMessagingPausedHelpModal} = load('features/user/components/modals/MessagingPausedHelpModal.tsx', {
		ModalCommands: {modal: (render) => render(), push: (element) => { dialog = element; }},
		macro: {useLingui: () => ({i18n: {locale: 'ru', _: () => 'Помощь'}})},
		'jsx-runtime': {jsx: (type, props) => typeof type === 'function' ? type(props) : props},
	});
	openMessagingPausedHelpModal();
	assert.match(dialog.message, /администратору/);
	assert.doesNotMatch(JSON.stringify(dialog), /mailto:|fluxer\./i);
});
