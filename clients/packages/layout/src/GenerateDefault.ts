// SPDX-License-Identifier: AGPL-3.0-or-later
// Раскладка по умолчанию — данными при сборке (Р163): людям без своей темы разборщик KDL не нужен.
// Запуск: pnpm --filter @kitsulan/layout generate; тест сверяет, что JSON не отстал от KDL.

import {readFileSync, writeFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import {parseLayout} from './ParseLayout';

const kdl = fileURLToPath(new URL('./default-layout.kdl', import.meta.url));
const json = fileURLToPath(new URL('./default-layout.json', import.meta.url));

const result = parseLayout(readFileSync(kdl, 'utf8'));
if (!result.ok) {
	for (const problem of result.problems) console.error(problem);
	process.exit(1);
}
writeFileSync(json, `${JSON.stringify(result.document, null, '\t')}\n`);
