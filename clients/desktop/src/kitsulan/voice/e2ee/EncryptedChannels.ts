// SPDX-License-Identifier: AGPL-3.0-or-later
// Какие звонки шифруются (Ш7д, Р326): звонок в личном — всегда, голосовой канал — флагом канала
// (`Channel.e2ee`). Флаги каналов ведёт зеркало сессии шлюза (`SessionMirror`); здесь — их копия для
// интерфейса Fluxer: у его каналов такого поля нет.

import {observable, runInAction} from 'mobx';

const encrypted = observable.set<string>();

/** Флаги каналов текущей сессии: id голосовых каналов с шифрованием. */
export function replaceEncryptedChannels(channelIds: ReadonlyArray<string>): void {
	runInAction(() => encrypted.replace(new Set(channelIds)));
}

/** Шифруется ли звонок в канале: личный (`guildId` null) — всегда. */
export function callEncrypted(guildId: string | null, channelId: string): boolean {
	return guildId === null || encrypted.has(channelId);
}
