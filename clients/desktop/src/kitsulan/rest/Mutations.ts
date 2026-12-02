// SPDX-License-Identifier: AGPL-3.0-or-later
// Мутации (Ш5.3г, Р104): команды, которые человек делает в чате, мост шлёт не по Connect, а через
// очередь ядра по шлюзу. Ядро доставит их и после обрыва, повтор сервер узнает по id.

import {requireGateway, type BridgeRequest} from '@app/kitsulan/rest/RestBridge';
import {create, type DescMessage, fromBinary, type MessageInitShape, type MessageShape, toBinary} from '@bufbuild/protobuf';
import {Code, ConnectError} from '@connectrpc/connect';
import {ErrorCode, ErrorSchema} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {type Mutation, MutationSchema, type MutationResult} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';

/** Вид мутации — имя варианта `gateway.v1.Mutation.kind`. */
export type MutationKind = Exclude<Mutation['kind']['case'], undefined>;

/** Номер поля вида в конверте: ядро кладёт тело запроса под ним как есть. */
export function mutationField(kind: MutationKind): number {
	const field = MutationSchema.fields.find((f) => f.localName === kind);
	if (field === undefined) throw new Error(`нет вида мутации ${kind}`);
	return field.number;
}

/**
 * Команда мутацией: ответ — как у вызова Connect, отказ — та же `ConnectError` с теми же подробностями,
 * поэтому разбор ошибок моста не меняется.
 */
export async function mutate<I extends DescMessage, O extends DescMessage>(
	request: BridgeRequest,
	kind: MutationKind,
	input: I,
	init: MessageInitShape<I>,
	output: O,
): Promise<MessageShape<O>> {
	const result = await requireGateway(request).mutate(kind, toBinary(input, create(input, init)));
	if (result.error !== undefined) throw connectErrorOf(result);
	return fromBinary(output, result.response);
}

const CODE_BY_ERROR: Partial<Record<ErrorCode, Code>> = {
	[ErrorCode.INVALID_ARGUMENT]: Code.InvalidArgument,
	[ErrorCode.LIMIT_EXCEEDED]: Code.FailedPrecondition,
	[ErrorCode.FAILED_PRECONDITION]: Code.FailedPrecondition,
	[ErrorCode.UNAUTHENTICATED]: Code.Unauthenticated,
	[ErrorCode.PERMISSION_DENIED]: Code.PermissionDenied,
	[ErrorCode.NOT_FOUND]: Code.NotFound,
	[ErrorCode.ALREADY_EXISTS]: Code.AlreadyExists,
	[ErrorCode.CONFLICT]: Code.Aborted,
	[ErrorCode.RATE_LIMITED]: Code.ResourceExhausted,
	[ErrorCode.UNAVAILABLE]: Code.Unavailable,
};

function connectErrorOf(result: MutationResult): ConnectError {
	const error = result.error ?? create(ErrorSchema, {code: ErrorCode.INTERNAL});
	const connectError = new ConnectError(error.message, CODE_BY_ERROR[error.code] ?? Code.Internal, undefined, [
		{desc: ErrorSchema, value: error},
	]);
	// Прочие подробности — байтами, как их хранит ConnectError, разобранная из ответа Connect.
	for (const detail of result.details) connectError.details.push({type: detail.type, value: detail.value});
	return connectError;
}
