// SPDX-License-Identifier: AGPL-3.0-or-later
// Чаты рядом в окне аккаунта (Ш5.4г, г3, Р183). Какие каналы показывать рядом, решает оболочка
// (сообщение `chats`, модель — `@kitsulan/workspace`); чат в фокусе — адрес окна, поэтому навигация,
// история и сочетания клавиш Fluxer работают как прежде. Соседний чат — тот же вид канала по своему
// каналу: без автопрочтения (прочитано — по фокусу), без участников, поиска и ветки (Р184). На
// телефоне чатов рядом нет. Здесь — только состояние: его читают и уведомления Fluxer.

import MobileLayout from '@app/features/ui/state/MobileLayout';
import type {ChatPaneInfo} from '@app/kitsulan/shell/FrameProtocol';
import {makeAutoObservable, observableRef} from 'mobx';

/** Канал адреса чата: `/channels/<сообщество или @me>/<канал>[/<сообщение>]`. */
export function chatChannelId(path: string): string | null {
	const [, root, , channelId] = path.split('/');
	return root === 'channels' && channelId !== undefined && channelId !== '' ? channelId : null;
}

class FrameChats {
	panes: ReadonlyArray<ChatPaneInfo> = [];

	constructor() {
		makeAutoObservable(this, {panes: observableRef}, {autoBind: true});
	}

	apply(panes: ReadonlyArray<ChatPaneInfo>): void {
		this.panes = panes;
	}

	/** Чаты рядом показываются: их два и это не телефон. */
	get split(): boolean {
		return this.panes.length >= 2 && !MobileLayout.enabled;
	}

	get channelIds(): ReadonlySet<string> {
		return new Set(this.panes.flatMap((pane) => chatChannelId(pane.path) ?? []));
	}

	/** Канал виден в чате рядом — уведомление о нём не всплывает (Р183). */
	isVisible(channelId: string): boolean {
		return this.split && this.channelIds.has(channelId);
	}
}

export default new FrameChats();
