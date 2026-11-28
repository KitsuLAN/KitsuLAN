// SPDX-License-Identifier: AGPL-3.0-or-later
// Чаты рядом в окне аккаунта (Ш5.4г, г3, Р183). Какие каналы показывать рядом, решает оболочка
// (сообщение `chats`, модель — `@kitsulan/workspace`); чат в фокусе — адрес окна, поэтому навигация,
// история и сочетания клавиш Fluxer работают как прежде. Соседний чат — тот же вид канала по своему
// каналу: без автопрочтения (прочитано — по фокусу), без участников, поиска и ветки (Р184). На
// телефоне чатов рядом нет. Здесь — только состояние: его читают и уведомления Fluxer.
//
// Чат в отдельном окне (г4, Р185) — тоже чат этого окна: оболочка говорит какой (`popout`), окно
// открывает его механизмом Fluxer (`ChatPopout`). Он виден, но в фокусе — только когда в фокусе его
// окно: тогда он отмечается прочитанным и клавиши идут в его поле.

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
	/** Канал, на который адрес переводит щелчок в соседний чат: это смена фокуса, а не переход. */
	private focusSwitch: string | null = null;
	/** Адрес вкладки, чей чат в отдельном окне; `null` — такого нет. */
	popoutPath: string | null = null;
	/** Отдельное окно в фокусе. */
	popoutFocused = false;
	/** Само отдельное окно, пока открыто: его поднимают по просьбе оболочки. */
	private popoutWindow: Window | null = null;

	constructor() {
		makeAutoObservable<FrameChats, 'focusSwitch' | 'popoutWindow'>(
			this,
			{panes: observableRef, focusSwitch: false, popoutWindow: false},
			{autoBind: true},
		);
	}

	/** Щелчок в соседний чат: адрес — на его канал, без записи в историю и «недавние». */
	switchFocusTo(channelId: string): void {
		this.focusSwitch = channelId;
	}

	/** Переход на `channelId` — смена фокуса чата (раз): история каналов его не записывает. */
	consumeFocusSwitch(channelId: string): boolean {
		if (this.focusSwitch !== channelId) return false;
		this.focusSwitch = null;
		return true;
	}

	/** Канал показан в чате рядом или в отдельном окне — не в фокусе. */
	isSide(channelId: string, focusedChannelId: string | null): boolean {
		if (channelId === this.popoutChannelId) return !this.popoutFocused;
		return this.isVisible(channelId) && channelId !== focusedChannelId;
	}

	apply(panes: ReadonlyArray<ChatPaneInfo>): void {
		this.panes = panes;
	}

	applyPopout(path: string | null): void {
		this.popoutPath = path;
	}

	get popoutChannelId(): string | null {
		return this.popoutPath === null ? null : chatChannelId(this.popoutPath);
	}

	/** Отдельное окно открылось (`null` — закрылось): поднимать его и следить за фокусом. */
	attachPopoutWindow(popout: Window | null): void {
		this.popoutWindow = popout;
		this.popoutFocused = popout !== null && popout.document.hasFocus();
	}

	setPopoutFocused(focused: boolean): void {
		this.popoutFocused = focused;
	}

	/** Поднять отдельное окно: щелчок по его вкладке дал окну право на это. */
	raisePopout(): void {
		if (this.popoutWindow !== null && !this.popoutWindow.closed) this.popoutWindow.focus();
	}

	/** Окно аккаунта выгружается (перезагрузка оболочки) — отдельное окно закрывается с ним (Р188). */
	closePopoutWindow(): void {
		if (this.popoutWindow !== null && !this.popoutWindow.closed) this.popoutWindow.close();
	}

	/** Чаты рядом показываются: их два и это не телефон. */
	get split(): boolean {
		return this.panes.length >= 2 && !MobileLayout.enabled;
	}

	get channelIds(): ReadonlySet<string> {
		return new Set(this.panes.flatMap((pane) => chatChannelId(pane.path) ?? []));
	}

	/** Канал виден в чате рядом или в отдельном окне — уведомление о нём не всплывает (Р183). */
	isVisible(channelId: string): boolean {
		return (this.split && this.channelIds.has(channelId)) || channelId === this.popoutChannelId;
	}
}

export default new FrameChats();
