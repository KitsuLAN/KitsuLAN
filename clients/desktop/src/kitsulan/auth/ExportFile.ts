// SPDX-License-Identifier: AGPL-3.0-or-later
// Склеиваем страницы без разбора чисел в JS и без копии всей истории в одной строке.
export async function exportFile(
	read: (cursor: string) => Promise<{accountJson: string; messagesJson: string; nextCursor: string}>,
	progress: (pages: number) => void,
	signal: AbortSignal,
): Promise<Blob> {
	const parts: BlobPart[] = [];
	let cursor = '';
	let hasRows = false;
	let count = 0;
	do {
		signal.throwIfAborted();
		const page = await read(cursor);
		signal.throwIfAborted();
		if (!cursor) {
			if (!page.accountJson.startsWith('{') || !page.accountJson.endsWith('}')) throw Error('Invalid account');
			parts.push(page.accountJson.slice(0, -1), page.accountJson === '{}' ? '' : ',', '"messages":[');
		}
		if (!page.messagesJson.startsWith('[') || !page.messagesJson.endsWith(']')) throw Error('Invalid messages');
		const rows = page.messagesJson.slice(1, -1);
		if (rows) {
			if (hasRows) parts.push(',');
			parts.push(rows);
			hasRows = true;
		}
		if (cursor && page.nextCursor === cursor) throw Error('Repeated cursor');
		cursor = page.nextCursor;
		progress(++count);
	} while (cursor);
	parts.push(']}');
	return new Blob(parts, {type: 'application/json'});
}
