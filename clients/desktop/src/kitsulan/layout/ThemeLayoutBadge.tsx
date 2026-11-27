// SPDX-License-Identifier: AGPL-3.0-or-later
// Метка в строке темы (Ш5.4в3, Р175): тема несёт раскладку; если она действует и не разобралась —
// первая ошибка с местом (раскладка не применена, осталась прежняя).

import LayoutStore from '@app/kitsulan/layout/LayoutStore';
import {useLayoutProblemText} from '@app/kitsulan/layout/LayoutProblems';
import styles from '@app/kitsulan/layout/ThemeLayoutBadge.module.css';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';

const HAS_LAYOUT = msg({message: 'Own layout', comment: 'Label of a theme that carries a layout file.'});
const NOT_APPLIED = msg({
	message: 'Layout not applied: {problem}',
	comment: 'Label of a theme whose layout file has errors; {problem} is the first one with its line:column.',
});

export const ThemeLayoutBadge = observer(({themeId, layout}: {themeId: string; layout: string | undefined}) => {
	const {i18n} = useLingui();
	const text = useLayoutProblemText();
	if (layout === undefined) return null;
	const error =
		LayoutStore.problemsThemeId === themeId
			? LayoutStore.problems.find((problem) => problem.severity === 'error')
			: undefined;
	return error === undefined ? (
		<span className={styles.badge}>{i18n._(HAS_LAYOUT)}</span>
	) : (
		<span className={styles.error}>{i18n._(NOT_APPLIED, {problem: text(error)})}</span>
	);
});
