// SPDX-License-Identifier: AGPL-3.0-or-later
// Жалобы администраторам инстанса (паритет 2.4, Р365): форма и подача Fluxer — REST
// `GET /reports/flows/:target_type`, `POST /reports/flows/{message,user,guild}/submissions` → `ReportService` ядра.
// Форма — данные ядра в форме ответа Fluxer; ошибки подачи — коды Fluxer, по которым его окно жалобы
// показывает своё: форма изменилась, уже жаловались, слишком часто, своя или неизвестная цель.

import {isoFromMs} from '@app/kitsulan/gateway/translate/Common';
import {invalidField} from '@app/kitsulan/rest/ChannelRoutes';
import {id, snowflake} from '@app/kitsulan/rest/Convert';
import {type BridgeRequest, fluxerError, type Route, route} from '@app/kitsulan/rest/RestBridge';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {errorText, fieldText} from '@app/kitsulan/ErrorTexts';
import type {MessageInitShape} from '@bufbuild/protobuf';
import {Code, ConnectError} from '@connectrpc/connect';
import {APIErrorCodes} from '@fluxer/constants/src/ApiErrorCodes';
import type {
	ReportFlowOutcome as FluxerOutcome,
	ReportFlowResponse,
	ReportFlowScreen as FluxerScreen,
	ReportFlowTargetType,
} from '@fluxer/schema/src/domains/report/ReportFlowSchemas';
import type {ReportResponse} from '@fluxer/schema/src/domains/report/ReportSchemas';
import {
	type ReportFlowOutcome,
	type ReportFlowScreen,
	ReportTargetType,
	type SubmitReportRequestSchema,
} from '@kitsulan/proto/kitsulan/report/v1/report_pb';

const TARGETS: Readonly<Record<ReportFlowTargetType, ReportTargetType>> = {
	message: ReportTargetType.MESSAGE,
	user: ReportTargetType.USER,
	guild: ReportTargetType.GUILD,
};

const TARGET_NAMES: ReadonlyMap<ReportTargetType, ReportFlowTargetType> = new Map(
	Object.entries(TARGETS).map(([name, type]) => [type, name as ReportFlowTargetType]),
);

function targetOf(request: BridgeRequest): ReportFlowTargetType {
	const target = request.params.target_type;
	if (target !== 'message' && target !== 'user' && target !== 'guild') {
		throw invalidField(request, 'target_type');
	}
	return target;
}

const bodyOf = (request: BridgeRequest): Record<string, unknown> =>
	typeof request.body === 'object' && request.body !== null ? (request.body as Record<string, unknown>) : {};

const textOf = (value: unknown): string => (typeof value === 'string' ? value : '');

function outcome(value: ReportFlowOutcome | undefined): FluxerOutcome {
	const none = {screen_id: null, reason: null, notice_id: null, url: null};
	switch (value?.outcome.case) {
		case 'screenId':
			return {...none, type: 'screen', screen_id: value.outcome.value};
		case 'reason':
			return {...none, type: 'submit', reason: value.outcome.value};
		case 'end':
			return {...none, type: 'end', notice_id: value.outcome.value.noticeId || null};
		case 'url':
			return {...none, type: 'link', url: value.outcome.value};
		default:
			return {...none, type: 'end'};
	}
}

function screen(value: ReportFlowScreen): FluxerScreen {
	return {
		id: value.id,
		title: value.title,
		subtitle: value.subtitle || null,
		urgent: value.urgent,
		options: value.options.map((option) => ({id: option.id, label: option.label, outcome: outcome(option.outcome)})),
		options_heading: null,
		checklist: value.checklist
			? {
					items: value.checklist.items.map((item) => ({
						id: item.id,
						label: item.label,
						description: item.description || null,
					})),
					min_checked: value.checklist.minChecked,
					outcome: outcome(value.checklist.outcome),
				}
			: null,
		next_screen_id: value.nextScreenId || null,
	};
}

/** Форма жалобы: у KitsuLAN только `in_app` — страницы DSA нет (Р358). */
async function getFlow(request: BridgeRequest): Promise<ReportFlowResponse> {
	const target = targetOf(request);
	const surface = request.query.get('surface') ?? 'in_app';
	if (surface !== 'in_app') throw invalidField(request, 'surface');
	const flow = await request.api.report.getReportFlow(
		{targetType: TARGETS[target], locale: request.query.get('locale') ?? ''},
		{signal: request.signal},
	);
	return {
		target_type: TARGET_NAMES.get(flow.targetType) ?? target,
		surface: 'in_app',
		revision_hash: flow.revisionHash,
		locale: flow.locale,
		start_screen_id: flow.startScreenId,
		guidelines_url: flow.guidelinesUrl || null,
		screens: flow.screens.map(screen),
		notices: flow.notices.map((notice) => ({id: notice.id, title: notice.title, body: notice.body})),
	};
}

type SubmitInit = MessageInitShape<typeof SubmitReportRequestSchema>;

function stepsOf(request: BridgeRequest, value: unknown): SubmitInit['steps'] {
	if (!Array.isArray(value)) throw invalidField(request, 'steps');
	return value.map((step: unknown, index) => {
		if (typeof step !== 'object' || step === null) throw invalidField(request, `steps.${index}`);
		const {screen_id, option_id, item_ids} = step as Record<string, unknown>;
		if (typeof screen_id !== 'string') throw invalidField(request, `steps.${index}.screen_id`);
		if (option_id !== undefined && typeof option_id !== 'string') {
			throw invalidField(request, `steps.${index}.option_id`);
		}
		if (item_ids !== undefined && !(Array.isArray(item_ids) && item_ids.every((item) => typeof item === 'string'))) {
			throw invalidField(request, `steps.${index}.item_ids`);
		}
		return {screenId: screen_id, optionId: option_id ?? '', itemIds: (item_ids as Array<string> | undefined) ?? []};
	});
}

function targetFields(request: BridgeRequest, target: ReportFlowTargetType): SubmitInit['target'] {
	const body = bodyOf(request);
	switch (target) {
		case 'message':
			return {
				case: 'message',
				value: {channelId: snowflake(body.channel_id), messageId: snowflake(body.message_id)},
			};
		case 'user':
			return {case: 'user', value: {userId: snowflake(body.user_id), guildId: snowflake(body.guild_id)}};
		case 'guild':
			return {case: 'guild', value: {guildId: snowflake(body.guild_id), inviteCode: textOf(body.invite_code)}};
	}
}

// Цель не найдена — код Fluxer `UNKNOWN_*`, своя — `CANNOT_REPORT_*`: их окно жалобы показывает текстом ошибки.
// Остальное — общим переводом моста: уже жаловались — 409 `CONFLICT`, часто — 429, форма изменилась —
// `REPORT_FLOW_OUTDATED` (`FLUXER_CODE_BY_REASON`).
const UNKNOWN: Readonly<Record<ReportFlowTargetType, string>> = {
	message: APIErrorCodes.UNKNOWN_MESSAGE,
	user: APIErrorCodes.UNKNOWN_USER,
	guild: APIErrorCodes.UNKNOWN_GUILD,
};

const OWN: Readonly<Record<string, string>> = {
	message_id: APIErrorCodes.CANNOT_REPORT_OWN_MESSAGE,
	user_id: APIErrorCodes.CANNOT_REPORT_YOURSELF,
	guild_id: APIErrorCodes.CANNOT_REPORT_OWN_GUILD,
};

function submitError(request: BridgeRequest, target: ReportFlowTargetType, error: unknown): unknown {
	if (!(error instanceof ConnectError)) return error;
	const detail = kitsulanError(error);
	if (detail === null) return error;
	if (error.code === Code.NotFound) {
		return fluxerError(request.method, request.path, 404, UNKNOWN[target], errorText(detail));
	}
	const violation = detail.fieldViolations[0];
	if (error.code !== Code.InvalidArgument || violation === undefined) return error;
	// Ответ не по форме: окно Fluxer начинает жалобу заново (`data.step_index` — как у Fluxer).
	const step = /^steps\.(\d+)$/.exec(violation.field);
	if (step) {
		const code = APIErrorCodes.INVALID_REPORT_FLOW_ANSWERS;
		const failure = fluxerError(request.method, request.path, 400, code, fieldText(violation));
		Object.assign(failure.body as object, {data: {step_index: Number(step[1])}});
		return failure;
	}
	const own = OWN[violation.field];
	return own === undefined ? error : fluxerError(request.method, request.path, 400, own, fieldText(violation));
}

function submit(target: ReportFlowTargetType) {
	return async (request: BridgeRequest): Promise<ReportResponse> => {
		const body = bodyOf(request);
		const init: SubmitInit = {
			target: targetFields(request, target),
			revisionHash: textOf(body.revision_hash),
			steps: stepsOf(request, body.steps),
			locale: textOf(body.locale),
		};
		try {
			const response = await request.api.report.submitReport(init, {signal: request.signal});
			return {report_id: id(response.reportId), status: 'pending', reported_at: isoFromMs(response.reportedAtMs)};
		} catch (error) {
			throw submitError(request, target, error);
		}
	};
}

export const REPORT_ROUTES: ReadonlyArray<Route> = [
	route('GET', '/reports/flows/:target_type', getFlow),
	route('POST', '/reports/flows/message/submissions', submit('message')),
	route('POST', '/reports/flows/user/submissions', submit('user')),
	route('POST', '/reports/flows/guild/submissions', submit('guild')),
];
