// SPDX-License-Identifier: AGPL-3.0-or-later

import {create} from '@bufbuild/protobuf';
import {
	Audience,
	type Block,
	BlockSchema,
	BlockWidth,
	LiveChannelsBlockSchema,
	MembersBlockSchema,
	TextBlockSchema,
} from '@kitsulan/proto/kitsulan/page/v1/page_pb';

/** Лобби, которое не настраивали (Р172): описание, живые каналы, участники. */
export function defaultLobby(description: string): Array<Block> {
	const block = (id: bigint, width: BlockWidth, kind: Block['kind']) =>
		create(BlockSchema, {id, width, audience: Audience.EVERYONE, kind});
	const blocks: Array<Block> = [];
	if (description.trim() !== '') {
		blocks.push(block(1n, BlockWidth.FULL, {case: 'text', value: create(TextBlockSchema, {markdown: description})}));
	}
	blocks.push(
		block(2n, BlockWidth.HALF, {case: 'liveChannels', value: create(LiveChannelsBlockSchema, {limit: 5})}),
		block(3n, BlockWidth.HALF, {case: 'members', value: create(MembersBlockSchema)}),
	);
	return blocks;
}
