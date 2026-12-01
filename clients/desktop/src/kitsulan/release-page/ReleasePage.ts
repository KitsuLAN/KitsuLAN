// SPDX-License-Identifier: AGPL-3.0-or-later
// Страница релиза (Р307, разбор «В»): `/r/{сообщество}/{название}` читается без входа и без ядра. Узел
// инстанса (`/files` того же адреса — его отдаёт край) даёт указатель релиза и манифест; подпись
// указателя, адрес манифеста и пути в нём проверяет ядро клиента (WASM, `kitsunebi-core::release`).
// Файлы — прямые ссылки на узел по адресу содержимого. Отдельный вход сборки: без Fluxer и React.

import './ReleasePage.css';
import initCore, {
	Blake3,
	parseReleaseManifest,
	verifyReleasePointer,
} from '@pkgs/kitsulan_client_core/kitsulan_client_core';
import coreWasmUrl from '@pkgs/kitsulan_client_core/kitsulan_client_core_bg.wasm';

interface Pointer {
	readonly issuer: string;
	readonly namespace: string;
	readonly name: string;
	readonly seq: number;
	readonly manifest: Uint8Array | null;
	readonly issuedAt: number;
}

interface Manifest {
	readonly name: string;
	readonly version: string;
	readonly notes: string;
	readonly files: ReadonlyArray<{readonly path: string; readonly blake3: Uint8Array; readonly size: number}>;
}

const RU = {
	loading: 'Загружаем релиз…',
	notFound: 'Такого релиза нет.',
	withdrawn: 'Релиз снят с публикации.',
	failed: 'Не удалось проверить релиз: ',
	published: 'Опубликован',
	version: 'версия',
	files: (n: number) => `${n} ${plural(n, 'файл', 'файла', 'файлов')}`,
	download: 'Скачать',
	launcher: 'Ссылка для лаунчера — по ней релиз проверяется и с зеркал:',
	copy: 'Скопировать',
	copied: 'Скопировано',
	checked: 'Подпись проверена. Издатель:',
	bytes: ['Б', 'КиБ', 'МиБ', 'ГиБ', 'ТиБ'],
};
const EN: typeof RU = {
	loading: 'Loading the release…',
	notFound: 'There is no such release.',
	withdrawn: 'This release was withdrawn.',
	failed: 'Could not verify the release: ',
	published: 'Published',
	version: 'version',
	files: (n: number) => `${n} ${n === 1 ? 'file' : 'files'}`,
	download: 'Download',
	launcher: 'Link for launchers — it verifies the release from mirrors too:',
	copy: 'Copy',
	copied: 'Copied',
	checked: 'Signature verified. Publisher:',
	bytes: ['B', 'KiB', 'MiB', 'GiB', 'TiB'],
};
const t = navigator.language.toLowerCase().startsWith('ru') ? RU : EN;

function plural(n: number, one: string, few: string, many: string): string {
	const tens = n % 100;
	const ones = n % 10;
	if (tens >= 11 && tens <= 14) return many;
	if (ones === 1) return one;
	if (ones >= 2 && ones <= 4) return few;
	return many;
}

const hex = (bytes: Uint8Array): string => Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
const equal = (a: Uint8Array, b: Uint8Array): boolean => a.length === b.length && a.every((v, i) => v === b[i]);

function size(bytes: number): string {
	let value = bytes;
	let unit = 0;
	while (value >= 1024 && unit < t.bytes.length - 1) {
		value /= 1024;
		unit++;
	}
	const digits = unit === 0 || value >= 100 ? 0 : 1;
	return `${value.toLocaleString(navigator.language, {maximumFractionDigits: digits})} ${t.bytes[unit]}`;
}

function element<K extends keyof HTMLElementTagNameMap>(
	tag: K,
	attrs: Partial<Record<string, string>> = {},
	...children: Array<Node | string>
): HTMLElementTagNameMap[K] {
	const node = document.createElement(tag);
	for (const [key, value] of Object.entries(attrs)) if (value !== undefined) node.setAttribute(key, value);
	node.append(...children);
	return node;
}

const root = document.getElementById('release') as HTMLElement;
const show = (...nodes: Array<Node>) => root.replaceChildren(...nodes);
const state = (text: string, error = false) => show(element('p', {class: error ? 'state error' : 'state'}, text));

/** `/r/{сообщество}/{название}`; название — в адресе закодировано. */
function route(): {guildId: string; name: string} | null {
	const match = /^\/r\/(\d+)\/([^/]+)\/?$/u.exec(window.location.pathname);
	if (match === null) return null;
	try {
		return {guildId: match[1], name: decodeURIComponent(match[2])};
	} catch {
		return null;
	}
}

async function latest(files: string, namespace: string, name: string): Promise<Pointer | null> {
	const response = await fetch(
		`${files}/v1/public/releases/${encodeURIComponent(namespace)}/${encodeURIComponent(name)}`,
		{cache: 'no-cache'},
	);
	if (response.status === 404) return null;
	if (!response.ok) throw new Error(`узел ответил ${response.status}`);
	const {pointers} = (await response.json()) as {pointers: Array<string>};
	let best: Pointer | null = null;
	for (const token of pointers) {
		let pointer: Pointer;
		try {
			pointer = verifyReleasePointer(token) as Pointer;
		} catch {
			continue;
		}
		if (pointer.namespace !== namespace || pointer.name !== name) continue;
		if (best === null || pointer.seq > best.seq) best = pointer;
	}
	return best;
}

async function manifestOf(files: string, address: Uint8Array): Promise<Manifest> {
	const response = await fetch(`${files}/v1/public/${hex(address)}`);
	if (!response.ok) throw new Error(`манифест: узел ответил ${response.status}`);
	const bytes = new Uint8Array(await response.arrayBuffer());
	const hasher = new Blake3();
	hasher.update(bytes);
	if (!equal(hasher.finalize(), address)) throw new Error('манифест не сходится со своим адресом');
	return parseReleaseManifest(bytes) as Manifest;
}

function render(files: string, pointer: Pointer, manifest: Manifest): void {
	document.title = `${manifest.name} ${manifest.version} — KitsuLAN`;
	const total = manifest.files.reduce((sum, file) => sum + file.size, 0);
	const link = `kitsulan-release:${pointer.issuer}/${pointer.namespace}/${pointer.name}`;
	const copy = element('button', {type: 'button'}, t.copy);
	copy.addEventListener('click', () => {
		void navigator.clipboard?.writeText(link).then(() => {
			copy.textContent = t.copied;
		});
	});
	const published = new Date(pointer.issuedAt * 1000).toLocaleString(navigator.language);
	show(
		element('h1', {}, manifest.name, ' ', element('span', {class: 'version'}, `${t.version} ${manifest.version}`)),
		element('div', {class: 'meta'}, `${t.published} ${published}`),
		...(manifest.notes !== '' ? [element('div', {class: 'notes'}, manifest.notes)] : []),
		element('p', {class: 'summary'}, `${t.files(manifest.files.length)}, ${size(total)}`),
		element(
			'ul',
			{class: 'files'},
			...manifest.files.map((file) =>
				element(
					'li',
					{},
					element('span', {class: 'path'}, file.path),
					element('span', {class: 'size'}, size(file.size)),
					element(
						'a',
						{href: `${files}/v1/public/${hex(file.blake3)}`, download: file.path.split('/').pop() ?? file.path},
						t.download,
					),
				),
			),
		),
		element('p', {class: 'note'}, t.launcher),
		element('div', {class: 'launcher'}, element('code', {}, link), copy),
		element('p', {class: 'note'}, `${t.checked} ${pointer.issuer.slice(0, 24)}…`),
	);
}

async function main(): Promise<void> {
	state(t.loading);
	const at = route();
	if (at === null) {
		state(t.notFound);
		return;
	}
	// Узел инстанса — за краем того же адреса; ядро для этого не нужно.
	const files = `${window.location.origin}/files`;
	try {
		await initCore({module_or_path: coreWasmUrl});
		const pointer = await latest(files, `kitsulan:public:${at.guildId}`, at.name);
		if (pointer === null) {
			state(t.notFound);
			return;
		}
		if (pointer.manifest === null) {
			state(t.withdrawn);
			return;
		}
		render(files, pointer, await manifestOf(files, pointer.manifest));
	} catch (error) {
		state(t.failed + (error instanceof Error ? error.message : String(error)), true);
	}
}

void main();
