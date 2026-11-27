// SPDX-License-Identifier: AGPL-3.0-or-later
// Замечания к файлу раскладки для автора темы (Ш5.4в3, `docs/contracts/layout.md` § 4): место
// `строка:столбец` и что не так. Ошибка — раскладку не применяют; предупреждение — применяют без
// этого места.

import styles from '@app/kitsulan/layout/LayoutProblems.module.css';
import type {LayoutProblem, LayoutProblemCode} from '@kitsulan/layout/src/LayoutTypes';
import type {MessageDescriptor} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';

const COMMENT = 'Problem in a theme layout file (KDL). {detail} is a node, property or parser message.';

const MESSAGES: Readonly<Record<LayoutProblemCode, MessageDescriptor>> = {
	syntax: msg({message: 'Not valid KDL: {detail}', comment: COMMENT}),
	'v1-keyword': msg({message: '"{detail}" is KDL v1: write #{detail}', comment: COMMENT}),
	version: msg({message: 'The file must start with layout version=1', comment: COMMENT}),
	'missing-section': msg({message: 'Missing section: {detail}', comment: COMMENT}),
	'unknown-section': msg({message: 'Unknown section skipped: {detail}', comment: COMMENT}),
	variant: msg({message: '"{detail}" must contain exactly one node', comment: COMMENT}),
	'unknown-region': msg({message: 'Unknown region "{detail}": a placeholder is shown', comment: COMMENT}),
	'unknown-property': msg({message: 'Unknown property skipped: {detail}', comment: COMMENT}),
	'cross-axis': msg({message: '"{detail}" goes across the parent axis and is skipped', comment: COMMENT}),
	'bad-value': msg({message: 'Wrong value: {detail}', comment: COMMENT}),
	'size-conflict': msg({message: '"{detail}" has both a size and flex', comment: COMMENT}),
	children: msg({
		message: '"{detail}": a region has no children, a row or column needs at least one',
		comment: COMMENT,
	}),
	'missing-region': msg({message: 'Required region missing: {detail}', comment: COMMENT}),
	'duplicate-id': msg({message: 'Repeated id: {detail}', comment: COMMENT}),
	'resizable-needs-width': msg({message: '"{detail}" is resizable but has no size', comment: COMMENT}),
	'screen-name': msg({message: 'A screen needs a name: screen "name"', comment: COMMENT}),
};

/** Сколько замечаний показывать: дальше — «и ещё». */
const SHOWN = 6;

const MORE = msg({
	message: 'and {count} more',
	comment: 'Tail of the list of problems in a theme layout file when not all are shown.',
});

export function useLayoutProblemText(): (problem: LayoutProblem) => string {
	const {i18n} = useLingui();
	return (problem) => {
		const text = i18n._(MESSAGES[problem.code], {detail: problem.detail});
		return problem.at === null ? text : `${problem.at.line}:${problem.at.column} — ${text}`;
	};
}

export function LayoutProblems({problems}: {problems: ReadonlyArray<LayoutProblem>}) {
	const {i18n} = useLingui();
	const text = useLayoutProblemText();
	if (problems.length === 0) return null;
	return (
		<ul className={styles.list}>
			{problems.slice(0, SHOWN).map((problem, index) => (
				<li key={index} className={problem.severity === 'error' ? styles.error : styles.warning}>
					{text(problem)}
				</li>
			))}
			{problems.length > SHOWN && <li className={styles.more}>{i18n._(MORE, {count: problems.length - SHOWN})}</li>}
		</ul>
	);
}
