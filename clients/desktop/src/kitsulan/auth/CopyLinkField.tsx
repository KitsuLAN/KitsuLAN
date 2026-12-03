// SPDX-License-Identifier: AGPL-3.0-or-later
// Ссылка с кодом полем и кнопкой «Скопировать» рядом — для входа с другого устройства (Ш5.5) и ключа
// через ядро (Р334). Не `CopyLinkSection` Fluxer: там кнопка внутри поля и закрывает конец длинной
// ссылки (поле оставляет под неё 3rem).

import {COPIED_DESCRIPTOR} from '@app/features/i18n/utils/CommonMessageDescriptors';
import {Button, ButtonVariant} from '@app/features/ui/button/Button';
import {Input} from '@app/features/ui/components/form/FormInput';
import styles from '@app/kitsulan/auth/CopyLinkField.module.css';
import {useCopyLinkHandler} from '@app/lib/copy-link';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {type ReactElement, useEffect, useState} from 'react';

const COPY_DESCRIPTOR = msg({
	message: 'Copy',
	comment: 'Button next to a read-only field with a link: copies the link.',
});

export function CopyLinkField({label, link}: {label: string; link: string}): ReactElement {
	const {i18n} = useLingui();
	const copyLink = useCopyLinkHandler(link, true);
	const [copied, setCopied] = useState(false);
	useEffect(() => {
		setCopied(false);
	}, [link]);
	useEffect(() => {
		if (!copied) return;
		const timer = setTimeout(() => setCopied(false), 2000);
		return () => clearTimeout(timer);
	}, [copied]);
	const copy = async () => {
		if (await copyLink()) setCopied(true);
	};
	return (
		<div className={styles.field}>
			<p className={styles.label}>{label}</p>
			<div className={styles.row}>
				<div className={styles.input}>
					<Input readOnly value={link} onClick={(event) => event.currentTarget.select()} />
				</div>
				<Button variant={ButtonVariant.SECONDARY} small fitContent onClick={copy}>
					{i18n._(copied ? COPIED_DESCRIPTOR : COPY_DESCRIPTOR)}
				</Button>
			</div>
		</div>
	);
}
