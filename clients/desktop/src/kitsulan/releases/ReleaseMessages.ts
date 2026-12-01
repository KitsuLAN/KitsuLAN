// SPDX-License-Identifier: AGPL-3.0-or-later
// Версии релизов по сообщениям (Р307): ядро шлёт `ReleaseInfo` в сообщении-версии канала «Релизы».
// Переводчик сообщений кладёт её сюда, карточка (`ReleaseMessage`) читает по id сообщения: модель
// сообщения Fluxer о релизах не знает. Следующая версия и снятие с публикации приходят правкой
// сообщения и обновляют запись.

import type {ReleaseInfo} from '@kitsulan/proto/kitsulan/message/v1/message_pb';
import {observable, runInAction} from 'mobx';

export interface ReleaseVersion {
	readonly guildId: string;
	readonly channelId: string;
	readonly name: string;
	readonly version: string;
	readonly notes: string;
	readonly seq: number;
	/** Адрес манифеста, hex. */
	readonly manifest: string;
	readonly fileCount: number;
	readonly sizeBytes: number;
	readonly namespace: string;
	readonly superseded: boolean;
	readonly withdrawn: boolean;
}

const hex = (bytes: Uint8Array): string => Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');

// Записи неизменяемые, карта неглубокая: запись можно отдать в воркер или окно без прокси MobX.
const versions = observable.map<string, ReleaseVersion>({}, {deep: false});

export function rememberRelease(messageId: string, guildId: string, channelId: string, info: ReleaseInfo): void {
	const version: ReleaseVersion = {
		guildId,
		channelId,
		name: info.name,
		version: info.version,
		notes: info.notes,
		seq: Number(info.seq),
		manifest: hex(info.manifest),
		fileCount: info.fileCount,
		sizeBytes: Number(info.sizeBytes),
		namespace: info.namespace,
		superseded: info.superseded,
		withdrawn: info.withdrawn,
	};
	runInAction(() => versions.set(messageId, version));
}

export const releaseOf = (messageId: string): ReleaseVersion | undefined => versions.get(messageId);
