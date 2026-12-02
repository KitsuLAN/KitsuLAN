// SPDX-License-Identifier: AGPL-3.0-or-later

declare module '*.css';

declare module '*.svg' {
	const url: string;
	export default url;
}

declare module '*.svg?react' {
	import type {FunctionComponent, SVGProps} from 'react';

	const ReactComponent: FunctionComponent<SVGProps<SVGSVGElement>>;
	export default ReactComponent;
}

declare module '*.png' {
	const url: string;
	export default url;
}

declare module '*.webp' {
	const url: string;
	export default url;
}

declare module '*.avif' {
	const url: string;
	export default url;
}

declare module '*.mp3' {
	const url: string;
	export default url;
}

declare module '*.ogg' {
	const url: string;
	export default url;
}

declare module '@arborium/*/grammar.js' {
	const grammar: unknown;
	export default grammar;
}

declare module '@arborium/*/grammar_bg.wasm' {
	const url: string;
	export default url;
}

declare module '@pkgs/markdown_parser/markdown_parser.wasm' {
	const url: string;
	export default url;
}

declare module '@arborium/arborium/arborium_host_bg.wasm' {
	const url: string;
	export default url;
}

declare module '@pkgs/libfluxcore/libfluxcore_bg.wasm' {
	const url: string;
	export default url;
}

// KitsuLAN: WASM ядра клиента (шлюз сессии) — адрес файла, как у libfluxcore.
declare module '@pkgs/kitsulan_client_core/kitsulan_client_core_bg.wasm' {
	const url: string;
	export default url;
}

// KitsuLAN: WASM шифрования звонков (Ш7д) — главный поток и воркер шифрования.
declare module '@pkgs/kitsulan_e2e/kitsulan_e2e_bg.wasm' {
	const url: string;
	export default url;
}

declare module '@pkgs/libfluxwebp/libfluxwebp_bg.wasm' {
	const url: string;
	export default url;
}

declare module '@pkgs/libfluxwebp/libfluxwebp_simd_bg.wasm' {
	const url: string;
	export default url;
}
