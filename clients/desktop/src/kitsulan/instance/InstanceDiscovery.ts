// SPDX-License-Identifier: AGPL-3.0-or-later

import {rememberEmail} from '@app/kitsulan/auth/Email';
import {KitsulanCapabilities} from '@app/kitsulan/Capabilities';
import {rememberInstanceFiles} from '@app/kitsulan/instance/InstanceFiles';
import {rememberInstancePasskeys} from '@app/kitsulan/instance/InstancePasskeys';
import {rememberExternalShortLinks} from '@app/kitsulan/instance/InstanceShortLinks';
import {rememberSso} from '@app/kitsulan/instance/InstanceSso';
import {rememberInstanceVoice} from '@app/kitsulan/instance/InstanceVoice';
import {createKitsulanApi, type KitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import {
	type InstanceDiscoveryDocument,
	parseInstanceDiscoveryDocument,
} from '@fluxer/instance_bootstrap/src/Discovery';
import {DEFAULT_STOCK_LIMITS} from '@fluxer/limits/src/LimitDefaults';
import {RegistrationMode} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';
import type {GetInstanceInfoResponse} from '@kitsulan/proto/kitsulan/instance/v1/instance_pb';

/** Описание инстанса KitsuLAN глазами клиента: документ в формате Fluxer и наш ответ как есть. */
export interface KitsulanInstanceDiscovery {
	readonly url: string;
	readonly document: InstanceDiscoveryDocument;
	readonly info: GetInstanceInfoResponse;
}

/** Адрес ядра без хвостовых `/`: `https://chat.example/` → `https://chat.example`. */
export function instanceBaseUrl(input: string): string {
	return input.trim().replace(/\/+$/, '');
}

/**
 * Описание инстанса — из `GetInstanceInfo`, вместо `/.well-known/fluxer` (Р56). Клиент Fluxer
 * ждёт документ своего формата: собираем его по образцу их заготовки для своего инстанса
 * (`SELF_HOSTED_API_TOPOLOGY_DOCUMENT`) и прогоняем их же разборщиком — он и проверит.
 */
export async function discoverKitsulanInstance(
	input: string,
	signal?: AbortSignal,
	api: KitsulanApi = createKitsulanApi(instanceBaseUrl(input)),
): Promise<KitsulanInstanceDiscovery> {
	const base = instanceBaseUrl(input);
	const info = await api.instance.getInstanceInfo({}, {signal});
	rememberInstanceFiles(base, info.filesUrl, Number(info.limits?.largeAttachmentBytes ?? 0n), info.publicFiles);
	rememberInstanceVoice(base, info.limits?.maxVoiceBitrate ?? 0, info.voiceNodes);
	rememberEmail(base, info.emailEnabled);
	rememberSso(base, info.connectionProviders ?? []);
	rememberInstancePasskeys(base, info.instance?.passkeys ?? false);
	rememberExternalShortLinks(base, info.externalShortLinks);
	return {url: base, info, document: parseInstanceDiscoveryDocument(fluxerDocument(base, info))};
}

/**
 * Пределы Fluxer: всё, как у его self-hosted без премиума (Р61), кроме того, что задаёт ядро, —
 * размер и число вложений (Р202), размер аватара и баннера, потолки видео (Р323). Длина сообщения та
 * же, что проверяет ядро, — 4000 символов.
 */
function limits(info: GetInstanceInfoResponse): Record<string, number> {
	const instance = info.limits;
	if (instance === undefined) return DEFAULT_STOCK_LIMITS;
	return {
		...DEFAULT_STOCK_LIMITS,
		...(instance.maxGroupDmMembers > 0 && {max_group_dm_recipients: instance.maxGroupDmMembers}),
		...(instance.maxSavedMedia > 0 && {max_favorite_memes: instance.maxSavedMedia}),
		...(instance.maxBookmarks > 0 && {max_bookmarks: instance.maxBookmarks}),
		max_attachment_file_size: Number(instance.maxAttachmentBytes),
		max_attachments_per_message: instance.maxAttachmentsPerMessage,
		// Аватар и баннер (30.11): предел ядра; старое ядро не прислало — предел Fluxer.
		...(instance.maxProfileImageBytes > 0n && {avatar_max_size: Number(instance.maxProfileImageBytes)}),
		// Потолки видео (Ш7г, Р323) задаёт администратор: «высокое качество» Fluxer выключено, и он берёт
		// эти пределы; старое ядро их не прислало — пределы Fluxer по умолчанию.
		...(instance.maxScreenShareHeight > 0 && {
			feature_higher_video_quality: 0,
			max_screen_share_resolution: instance.maxScreenShareHeight,
			max_screen_share_frame_rate: instance.maxScreenShareFps,
			max_screen_share_bitrate: instance.maxScreenShareBitrate,
			max_camera_resolution: instance.maxCameraHeight,
		}),
	};
}

// Чего у KitsuLAN нет или ещё нет (капча, SSO и push Fluxer, премиум), — выключено. Голос — если у
// инстанса есть LiveKit (Ш7).
function fluxerDocument(base: string, info: GetInstanceInfoResponse): Record<string, unknown> {
	const gateway = `${base.replace(/^http/, 'ws')}/gateway`;
	return {
		api_code_version: 1,
		endpoints: {
			api: base,
			api_client: base,
			api_public: base,
			gateway,
			media: base,
			// Статика (картинки эмодзи) — с CDN, если администратор его задал, иначе с ядра.
			static_cdn: info.staticUrl || base,
			marketing: base,
			admin: base,
			invite: `${base}/invite`,
			gift: base,
			webapp: base,
		},
		captcha: {provider: 'none'},
		features: {
			voice_enabled: info.voice,
			stripe_enabled: false,
			self_hosted: true,
			presigned_attachment_uploads: false,
			emails_enabled: false,
			premium_enabled: false,
			// Каталога сообществ нет (Р58); у Fluxer отсутствие флага значит «включён».
			discovery_enabled: false,
			// Вход по имени пользователя, без почты и без #0000 (Р8, Р11).
			account_identity: 'username',
			tag_style: 'none',
		},
		gif: {provider: 'klipy', display_name: 'Klipy', attribution_required: false},
		sso: {enabled: false, enforced: false, display_name: null, button_label: null, redirect_uri: `${base}/sso`},
		// Приглашение на инстанс — «регистрационная ссылка» Fluxer: /register?registration_url=КОД.
		registration: {
			mode: registrationMode(info.registration),
			admin_registration_urls_enabled: info.registration === RegistrationMode.INVITE_ONLY,
		},
		community: {
			single_community: false,
			single_community_guild_id: null,
			direct_messages_disabled: false,
			// «Личные заметки» Fluxer — канал, которого ядро не знает (Р348): без флага Fluxer их показывает.
			personal_notes_enabled: KitsulanCapabilities.personalNotes,
		},
		services: {
			gif_enabled: true,
			youtube_enabled: false,
			bluesky_enabled: false,
			connection_providers: (info.connectionProviders ?? []).map(({id, name}) => ({id, name, icon_url: null})),
		},
		// Премиума нет — всем всё (Р61): одно правило без фильтров, как у self-hosted Fluxer.
		limits: {version: 1, traitDefinitions: [], rules: [{id: 'default', limits: limits(info)}]},
		push: {public_vapid_key: null},
		app_public: {
			branding: {
				product_name: info.instance?.name || null,
				// Визитка (Р111, Р291): значок над формой входа и фон за ней — до входа, по адресу на один файл.
				icon_url: publicImageUrl(info, info.instance?.iconBlake3),
				sign_in_backdrop_url: publicImageUrl(info, info.instance?.backgroundBlake3),
				symbol_url: null,
				logo_url: null,
				wordmark_url: null,
				favicon_url: null,
				theme_color: null,
			},
			setup: {configured: !info.setupRequired, admin_url: null},
			legal: {terms_url: null, privacy_url: null},
			registration: {collect_date_of_birth: false},
		},
	};
}

/** Гостевой адрес картинки визитки из ответа ядра; картинки нет — `null`. */
function publicImageUrl(info: GetInstanceInfoResponse, blake3: Uint8Array | undefined): string | null {
	if (blake3 === undefined || blake3.length === 0) return null;
	const image = info.publicImages.find((candidate) => equalBytes(candidate.blake3, blake3));
	return image?.url || null;
}

const equalBytes = (a: Uint8Array, b: Uint8Array): boolean =>
	a.length === b.length && a.every((byte, index) => byte === b[index]);

// «По приглашению» у Fluxer — закрытая регистрация, куда входят по инвайту.
function registrationMode(mode: RegistrationMode): 'open' | 'closed' {
	return mode === RegistrationMode.OPEN ? 'open' : 'closed';
}
