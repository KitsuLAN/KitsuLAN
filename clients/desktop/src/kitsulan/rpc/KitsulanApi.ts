// SPDX-License-Identifier: AGPL-3.0-or-later

import {type Client, ConnectError, createClient, type Interceptor} from '@connectrpc/connect';
import {createConnectTransport} from '@connectrpc/connect-web';
import {type Error as KitsulanError, ErrorSchema} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {DirectService} from '@kitsulan/proto/kitsulan/direct/v1/direct_pb';
import {GuildService} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {HomeService} from '@kitsulan/proto/kitsulan/home/v1/home_pb';
import {IdentityService} from '@kitsulan/proto/kitsulan/identity/v1/identity_pb';
import {InstanceService} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';
import {LinkService} from '@kitsulan/proto/kitsulan/link/v1/link_pb';
import {MessageService} from '@kitsulan/proto/kitsulan/message/v1/message_pb';
import {RelationshipService} from '@kitsulan/proto/kitsulan/relationship/v1/relationship_pb';
import {ReleaseService} from '@kitsulan/proto/kitsulan/release/v1/release_pb';
import {ReportService} from '@kitsulan/proto/kitsulan/report/v1/report_pb';
import {SettingsService} from '@kitsulan/proto/kitsulan/settings/v1/settings_pb';
import {ThreadService} from '@kitsulan/proto/kitsulan/thread/v1/thread_pb';
import {VoiceService} from '@kitsulan/proto/kitsulan/voice/v1/voice_pb';

/** Команды одного инстанса: по клиенту на сервис контракта. */
export interface KitsulanApi {
	readonly baseUrl: string;
	readonly instance: Client<typeof InstanceService>;
	readonly identity: Client<typeof IdentityService>;
	readonly guild: Client<typeof GuildService>;
	readonly message: Client<typeof MessageService>;
	readonly settings: Client<typeof SettingsService>;
	readonly relationship: Client<typeof RelationshipService>;
	readonly direct: Client<typeof DirectService>;
	readonly home: Client<typeof HomeService>;
	/** Релизы сообщества (Р307). */
	readonly release: Client<typeof ReleaseService>;
	/** Голос вне шлюза: превью показа экрана (Ш7г). */
	readonly voice: Client<typeof VoiceService>;
	/** Короткие ссылки `/s/<код>` (Р340). */
	readonly link: Client<typeof LinkService>;
	/** Ветки (Р360). */
	readonly thread: Client<typeof ThreadService>;
	/** Жалобы администраторам инстанса (Р365). */
	readonly report: Client<typeof ReportService>;
}

/** Адрес ядра → адрес команд: `https://chat.example` → `https://chat.example/rpc`. */
export function rpcBaseUrl(instanceUrl: string): string {
	return `${instanceUrl.replace(/\/+$/, '')}/rpc`;
}

/**
 * Клиенты Connect одного инстанса (docs/contracts/transport.md § 1): бинарный Protobuf,
 * токен сессии — в `Authorization`, когда он есть.
 */
export function createKitsulanApi(instanceUrl: string, getToken: () => string | null = () => null, fetcher?: typeof fetch): KitsulanApi {
	const auth: Interceptor = (next) => async (request) => {
		const token = getToken();
		if (token) request.header.set('Authorization', `Bearer ${token}`);
		return next(request);
	};
	const transport = createConnectTransport({
		baseUrl: rpcBaseUrl(instanceUrl),
		useBinaryFormat: true,
		interceptors: [auth],
		...(fetcher && {fetch: fetcher}),
	});
	return {
		baseUrl: instanceUrl,
		instance: createClient(InstanceService, transport),
		identity: createClient(IdentityService, transport),
		guild: createClient(GuildService, transport),
		message: createClient(MessageService, transport),
		settings: createClient(SettingsService, transport),
		relationship: createClient(RelationshipService, transport),
		direct: createClient(DirectService, transport),
		home: createClient(HomeService, transport),
		release: createClient(ReleaseService, transport),
		voice: createClient(VoiceService, transport),
		link: createClient(LinkService, transport),
		thread: createClient(ThreadService, transport),
		report: createClient(ReportService, transport),
	};
}

/** Ошибка ядра (`common.v1.Error`) из ошибки Connect; не наша — null. */
export function kitsulanError(error: unknown): KitsulanError | null {
	if (!(error instanceof ConnectError)) return null;
	return error.findDetails(ErrorSchema)[0] ?? null;
}
