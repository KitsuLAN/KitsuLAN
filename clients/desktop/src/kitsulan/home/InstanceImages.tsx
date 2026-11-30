// SPDX-License-Identifier: AGPL-3.0-or-later
// Визитка инстанса в редакторе главной (Р111, Р291): значок и фон экрана входа рядом с описанием.
// Картинка выбирается сразу, а грузится при сохранении главной — по паспорту ядра (`uploadProfileImage`);
// ядро проверит её и отпустит прежнюю. До входа их видно по адресу на один файл.

import {Button} from '@app/features/ui/button/Button';
import ProfileImages from '@app/kitsulan/files/ProfileImages';
import {uploadProfileImage} from '@app/kitsulan/files/ProfileImageUpload';
import styles from '@app/kitsulan/home/InstanceImages.module.css';
import pageStyles from '@app/kitsulan/page/PageEditor.module.css';
import {hex} from '@app/kitsulan/rest/Convert';
import type {KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {ProfileImageKind} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {MessageDescriptor} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useEffect, useRef, useState} from 'react';

const ICON = msg({message: 'Instance icon', comment: 'Instance icon field in the home page editor.'});
const ICON_HINT = msg({
	message: 'Shown on the sign-in screen and in the instance column.',
	comment: 'Hint under the instance icon field in the home page editor.',
});
const BACKGROUND = msg({
	message: 'Sign-in background',
	comment: 'Field in the home page editor: the image behind the sign-in form of the instance.',
});
const BACKGROUND_HINT = msg({
	message: 'Behind the sign-in and registration forms.',
	comment: 'Hint under the sign-in background field in the home page editor.',
});
const UPLOAD = msg({message: 'Upload image'});
const REMOVE = msg({message: 'Remove'});

/** Картинка визитки в правке: какая стоит (hex BLAKE3) и что с ней сделать при сохранении. */
export interface ImageDraft {
	readonly current: string | null;
	/** `undefined` — оставить, `null` — убрать, файл — поставить его. */
	readonly next: Blob | null | undefined;
}

export const imageDraft = (blake3: Uint8Array | undefined): ImageDraft => ({
	current: blake3 !== undefined && blake3.length > 0 ? hex(blake3) : null,
	next: undefined,
});

/** BLAKE3 для `UpdateInstanceSettings`: не меняли — `undefined`, убрали — пусто, новый файл — загрузить. */
export async function draftBlake3(
	api: KitsulanApi,
	draft: ImageDraft,
	kind: ProfileImageKind,
): Promise<Uint8Array | undefined> {
	if (draft.next === undefined) return undefined;
	if (draft.next === null) return new Uint8Array();
	return uploadProfileImage(api, kind, draft.next);
}

export const ICON_KIND = ProfileImageKind.INSTANCE_ICON;
export const BACKGROUND_KIND = ProfileImageKind.INSTANCE_BACKGROUND;

interface FieldProps {
	readonly draft: ImageDraft;
	readonly onChange: (draft: ImageDraft) => void;
	readonly wide: boolean;
	readonly label: MessageDescriptor;
	readonly hint: MessageDescriptor;
}

/** Адрес для показа: выбранный файл — свой адрес на время правки; стоящая картинка — по билету. */
function usePreview(draft: ImageDraft, size: number): string | null {
	const [objectUrl, setObjectUrl] = useState<string | null>(null);
	useEffect(() => {
		if (!(draft.next instanceof Blob)) {
			setObjectUrl(null);
			return;
		}
		const url = URL.createObjectURL(draft.next);
		setObjectUrl(url);
		return () => URL.revokeObjectURL(url);
	}, [draft.next]);
	if (draft.next === null) return null;
	if (draft.next !== undefined) return objectUrl;
	return draft.current === null ? null : ProfileImages.url(draft.current, size);
}

const InstanceImageField = observer(({draft, onChange, wide, label, hint}: FieldProps) => {
	const {i18n} = useLingui();
	const input = useRef<HTMLInputElement>(null);
	const preview = usePreview(draft, wide ? 640 : 128);
	const hasImage = draft.next instanceof Blob || (draft.next === undefined && draft.current !== null);
	return (
		<div className={pageStyles.field}>
			<span className={pageStyles.fieldLabel}>{i18n._(label)}</span>
			<div className={styles.row}>
				<div
					className={wide ? styles.background : styles.icon}
					style={preview === null ? undefined : {backgroundImage: `url("${preview}")`}}
				/>
				<div className={styles.actions}>
					<Button small variant="secondary" onClick={() => input.current?.click()}>
						{i18n._(UPLOAD)}
					</Button>
					{hasImage && (
						<Button small variant="secondary" onClick={() => onChange({...draft, next: null})}>
							{i18n._(REMOVE)}
						</Button>
					)}
				</div>
				<input
					ref={input}
					type="file"
					accept="image/png,image/jpeg,image/gif,image/webp,image/avif"
					hidden
					onChange={(event) => {
						const file = event.target.files?.[0];
						event.target.value = '';
						if (file !== undefined) onChange({...draft, next: file});
					}}
				/>
			</div>
			<span className={pageStyles.hint}>{i18n._(hint)}</span>
		</div>
	);
});

export function InstanceImages({
	icon,
	background,
	onIcon,
	onBackground,
}: {
	readonly icon: ImageDraft;
	readonly background: ImageDraft;
	readonly onIcon: (draft: ImageDraft) => void;
	readonly onBackground: (draft: ImageDraft) => void;
}) {
	return (
		<>
			<InstanceImageField draft={icon} onChange={onIcon} wide={false} label={ICON} hint={ICON_HINT} />
			<InstanceImageField
				draft={background}
				onChange={onBackground}
				wide={true}
				label={BACKGROUND}
				hint={BACKGROUND_HINT}
			/>
		</>
	);
}
