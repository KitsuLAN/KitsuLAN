// SPDX-License-Identifier: AGPL-3.0-or-later
// Трафик шлюза по видам кадров из ядра клиента (Р367): номера видов (`GatewayCore.traffic`) — в имена по
// схеме `gateway.v1`.

import type {DescMessage} from '@bufbuild/protobuf';
import {ClientFrameSchema, EventSchema, ServerFrameSchema} from '@kitsulan/proto/kitsulan/gateway/v1/gateway_pb';

export interface TrafficRow {
	/** `in` — кадры сервера, `out` — кадры клиента. */
	readonly direction: 'in' | 'out';
	/** Вид кадра по схеме, у события — `event.<вид>`; `unknown` — кадр не разобрался. */
	readonly kind: string;
	readonly frames: number;
	readonly bytes: number;
}

/** Чисел на вид в счёте ядра: направление, вид кадра, вид события, кадры, байты. */
const NUMBERS_PER_ROW = 5;
/** Номер `ServerFrame.kind.event`. */
const SERVER_FRAME_EVENT = 8;

function fieldName(schema: DescMessage, number: number): string {
	if (number === 0) return 'unknown';
	return schema.fields.find((field) => field.number === number)?.name ?? `#${number}`;
}

function kindName(out: boolean, frame: number, event: number): string {
	if (out) return fieldName(ClientFrameSchema, frame);
	if (frame === SERVER_FRAME_EVENT) return `event.${fieldName(EventSchema, event)}`;
	return fieldName(ServerFrameSchema, frame);
}

/** Плоский счёт ядра — в строки с именами видов. */
export function trafficRows(numbers: Float64Array): Array<TrafficRow> {
	const rows: Array<TrafficRow> = [];
	for (let i = 0; i + NUMBERS_PER_ROW <= numbers.length; i += NUMBERS_PER_ROW) {
		const out = numbers[i] === 1;
		rows.push({
			direction: out ? 'out' : 'in',
			kind: kindName(out, numbers[i + 1], numbers[i + 2]),
			frames: numbers[i + 3],
			bytes: numbers[i + 4],
		});
	}
	return rows;
}
