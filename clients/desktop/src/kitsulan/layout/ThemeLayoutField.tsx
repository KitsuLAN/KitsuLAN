// SPDX-License-Identifier: AGPL-3.0-or-later
// Раскладка темы в окне сведений о теме (Ш5.4в3, Р165, Р175): приложить файл `.kdl`, заменить,
// убрать. Файл с ошибками не прикладывается — ошибки видны сразу, с местом; с предупреждениями —
// прикладывается, предупреждения тоже видны. Сохраняется вместе со сведениями кнопкой «Сохранить».

import {Button} from '@app/features/ui/button/Button';
import {LayoutProblems} from '@app/kitsulan/layout/LayoutProblems';
import styles from '@app/kitsulan/layout/ThemeLayoutField.module.css';
import {parseLayoutText} from '@app/kitsulan/layout/LayoutStore';
import type {LayoutProblem} from '@kitsulan/layout/src/LayoutTypes';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {type ChangeEvent, useRef, useState} from 'react';

const LAYOUT = msg({
	message: 'App layout',
	comment: 'Section of the theme details modal: a KDL file that rearranges the app.',
});
const NONE = msg({
	message: 'No layout file: the theme only changes colors and styles.',
	comment: 'Theme details modal: the theme has no layout file.',
});
const ATTACHED = msg({
	message: 'Layout file attached: {lines, plural, one {# line} other {# lines}}.',
	comment: 'Theme details modal: the theme carries a layout file of this many lines.',
});
const ATTACH = msg({message: 'Attach a .kdl file', comment: 'Attaches a layout file to a theme.'});
const REPLACE = msg({message: 'Replace the file', comment: 'Replaces the layout file of a theme.'});
const REMOVE = msg({message: 'Remove the layout', comment: 'Removes the layout file from a theme.'});
const REJECTED = msg({
	message: 'The file was not attached: fix the errors and attach it again.',
	comment: 'Theme details modal: a layout file with errors is not attached.',
});

interface ThemeLayoutFieldProps {
	readonly value: string | undefined;
	readonly onChange: (layout: string | undefined) => void;
	readonly readOnly: boolean;
}

export function ThemeLayoutField({value, onChange, readOnly}: ThemeLayoutFieldProps) {
	const {i18n} = useLingui();
	const input = useRef<HTMLInputElement | null>(null);
	const [problems, setProblems] = useState<ReadonlyArray<LayoutProblem>>([]);
	const [rejected, setRejected] = useState(false);

	const attach = async (event: ChangeEvent<HTMLInputElement>) => {
		const file = event.target.files?.[0];
		event.target.value = '';
		if (file === undefined) return;
		const text = await file.text();
		const result = await parseLayoutText(text);
		setProblems(result.problems);
		setRejected(!result.ok);
		if (result.ok) onChange(text);
	};

	return (
		<div className={styles.field}>
			<span className={styles.label}>{i18n._(LAYOUT)}</span>
			<p className={styles.status}>
				{value === undefined ? i18n._(NONE) : i18n._(ATTACHED, {lines: value.split('\n').length})}
			</p>
			{!readOnly && (
				<div className={styles.actions}>
					<input ref={input} type="file" accept=".kdl,text/plain" hidden onChange={attach} />
					<Button small variant="secondary" onClick={() => input.current?.click()}>
						{i18n._(value === undefined ? ATTACH : REPLACE)}
					</Button>
					{value !== undefined && (
						<Button
							small
							variant="secondary"
							onClick={() => {
								onChange(undefined);
								setProblems([]);
								setRejected(false);
							}}
						>
							{i18n._(REMOVE)}
						</Button>
					)}
				</div>
			)}
			{rejected && <p className={styles.rejected}>{i18n._(REJECTED)}</p>}
			<LayoutProblems problems={problems} />
		</div>
	);
}
