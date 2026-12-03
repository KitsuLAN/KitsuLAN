// SPDX-License-Identifier: AGPL-3.0-or-later
// Проба React Compiler (Р333): `gating` компилятора — в сборке обе версии каждой скомпилированной функции,
// выбор — при загрузке модуля по этому флагу. Выключить — `kitsulan.perf.compiler = off` в хранилище
// (`__kitsulanPerf.setCompiler(false)`) и перезагрузить окно. Только профилирующая сборка с
// `KITSULAN_REACT_COMPILER=1`; сам модуль компилятором не обрабатывается.

import {getProtectedLocalStorage} from '@app/features/platform/state/ProtectedWebStorage';

export const COMPILER_FLAG_KEY = 'kitsulan.perf.compiler';

const enabled: boolean = (() => {
	try {
		return getProtectedLocalStorage()?.getItem(COMPILER_FLAG_KEY) !== 'off';
	} catch {
		return true;
	}
})();

/** Гейт компилятора вызывает его как функцию: `compilerEnabled() ? скомпилированная : исходная`. */
export function compilerEnabled(): boolean {
	return enabled;
}
