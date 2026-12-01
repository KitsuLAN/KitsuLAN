// SPDX-License-Identifier: AGPL-3.0-or-later
// Главная инстанса (Ш5.4а, Р110–Р121): страница от ядра клиента (`Synced`, `InstanceHomeUpdated`),
// отметки человека (настройки аккаунта `home_*`) и живые карточки закреплённых сообществ. Первые
// данные интерфейса, которые идут мимо хранилищ Fluxer (Р56): у Fluxer такого хранилища нет.

import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {bridgeGateway} from '@app/kitsulan/rest';
import {createKitsulanApi, type KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {create, toBinary} from '@bufbuild/protobuf';
import type {InstanceNotice} from '@fluxer/schema/src/domains/instance/InstanceSchemas';
import type {Event, Synced} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';
import {AckHomeRequestSchema, type HomeCard} from '@kitsulan/proto/kitsulan/home/v1/home_pb';
import {Audience, type Block, type Page, PageSchema} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import {UserFlag} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import type {UserSettings} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';
import {makeAutoObservable, runInAction} from 'mobx';

/** Команды инстанса этого окна с токеном его сессии. */
export function homeApi(): KitsulanApi {
	return createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
}

class HomeStore {
	/** Версия главной; 0 — главную ещё не задавали. */
	version = 0n;
	page: Page = create(PageSchema);
	/** До какой версии человек видел главную (Р115). */
	seenVersion = 0n;
	welcomeDismissed = false;
	isAdmin = false;
	/**
	 * Беда на сервере (Р298) — только администратору: проверки с бедой (`clock`, `disk`, `backup`).
	 * Подробности — в панели администратора (`/admin`).
	 */
	serverProblems: ReadonlyArray<string> = [];
	/** Визитка инстанса — администратору, для напоминания о пустой (Р136); `null` — ещё не узнали. */
	description: string | null = null;
	/** Карточки закреплённых сообществ по id (`GetHomeLive`); нет — ещё не пришли. */
	cards = new Map<bigint, HomeCard>();
	refreshAfterMs = 30_000;

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	/** Новичок — пока не нажал «Понятно» (Р115). */
	get newcomer(): boolean {
		return !this.welcomeDismissed;
	}

	/** Точка «новое на главной»: администратор что-то поменял с тех пор, как человек её видел. */
	get hasNews(): boolean {
		return this.version > this.seenVersion;
	}

	/** Блоки для этого человека: для новичков — пока он новичок. */
	get visibleBlocks(): ReadonlyArray<Block> {
		return this.page.blocks.filter((block) => block.audience !== Audience.NEWCOMERS || this.newcomer);
	}

	/** Точка у «Сервер» в настройках: на сервере беда, а это администратор. */
	get serverNeedsAttention(): boolean {
		return this.isAdmin && this.serverProblems.length > 0;
	}

	/** Срочное объявление в форме полосы Fluxer (`InstanceNoticeNagbar`). */
	get notice(): InstanceNotice | null {
		const notice = this.page.notice;
		if (notice === undefined) return null;
		const iso = (ms: bigint) => (ms > 0n ? new Date(Number(ms)).toISOString() : null);
		return {
			id: `kitsulan:${notice.id}`,
			message: notice.text,
			url: null,
			starts_at: iso(notice.startsAtMs),
			ends_at: iso(notice.endsAtMs),
		};
	}

	/** `Synced` от ядра: версия и страница всегда — ядро собирает их из своей модели. */
	applySynced(synced: Synced): void {
		this.version = synced.instanceVersion;
		this.page = synced.home ?? create(PageSchema);
		this.isAdmin = ((synced.user?.flags ?? 0) & (1 << UserFlag.INSTANCE_ADMIN)) !== 0;
		this.serverProblems = synced.instanceHealth?.problems ?? [];
		this.applySettings(synced.userSettings);
	}

	applyEvent(event: Event): void {
		switch (event.kind.case) {
			case 'instanceHomeUpdated':
				if (event.kind.value.version > this.version) {
					this.version = event.kind.value.version;
					this.page = event.kind.value.page ?? create(PageSchema);
				}
				return;
			case 'userSettingsUpdated':
				this.applySettings(event.kind.value.settings);
				return;
			case 'instanceHealthUpdated':
				this.serverProblems = event.kind.value.health?.problems ?? [];
				return;
			default:
				return;
		}
	}

	private applySettings(settings: UserSettings | undefined): void {
		if (settings === undefined) return;
		if (settings.homeSeenVersion !== undefined && settings.homeSeenVersion > this.seenVersion) {
			this.seenVersion = settings.homeSeenVersion;
		}
		if (settings.homeWelcomeDismissed === true) this.welcomeDismissed = true;
	}

	/** Живые карточки; ошибка сети — карточки остаются прежними. */
	async refreshLive(): Promise<void> {
		const live = await homeApi().home.getHomeLive({});
		runInAction(() => {
			this.cards = new Map(live.cards.map((card) => [card.community?.guildId ?? 0n, card]));
			if (live.refreshAfterMs > 0) this.refreshAfterMs = live.refreshAfterMs;
		});
	}

	/** Визитка — из `GetInstanceInfo`; ошибка сети — напоминания просто нет. */
	async loadDescription(): Promise<void> {
		try {
			const info = await homeApi().instance.getInstanceInfo({});
			this.setDescription(info.instance?.description ?? '');
		} catch {
			// Напоминание подождёт следующего открытия главной.
		}
	}

	setDescription(description: string): void {
		this.description = description.trim();
	}

	/** Вступить с главной; сообщество придёт событием, как по инвайту. */
	async join(guildId: bigint): Promise<void> {
		await homeApi().home.joinGuildFromHome({guildId});
		await this.refreshLive();
	}

	/** Главная на экране: всё видено до текущей версии. */
	markSeen(): void {
		if (!this.hasNews) return;
		this.seenVersion = this.version;
		this.ack({seenVersion: this.version});
	}

	/** «Понятно» под приветствием новичкам — на всех устройствах. */
	dismissWelcome(): void {
		if (this.welcomeDismissed) return;
		this.welcomeDismissed = true;
		this.ack({dismissWelcome: true});
	}

	// Офлайн-действие — мутацией шлюза: ядро досылает её после обрыва (Ш5.3г).
	private ack(request: {seenVersion?: bigint; dismissWelcome?: boolean}): void {
		const gateway = bridgeGateway();
		if (gateway === null) return;
		gateway.mutate('ackHome', toBinary(AckHomeRequestSchema, create(AckHomeRequestSchema, request))).catch(() => {
			// Отказ не опасен: отметка вернётся из настроек аккаунта при следующем `Synced`.
		});
	}
}

export default new HomeStore();
