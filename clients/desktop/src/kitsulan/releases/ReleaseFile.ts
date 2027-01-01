// SPDX-License-Identifier: AGPL-3.0-or-later

// У внешнего узла браузер может открыть файл в чате, проигнорировав download.
// Ограничиваем буфер даже при неверном Content-Length. Большие файлы идут
// через штатный загрузчик или прямую ссылку без буферизации в JS.
export const MAX_RELEASE_BLOB = 64 * 1024 * 1024;

export async function verifiedReleaseBlob(
	base: string,
	file: {size: number; blake3: string},
	digest: (blob: Blob) => Promise<string>,
): Promise<Blob> {
	if (!Number.isSafeInteger(file.size) || file.size < 1 || file.size > MAX_RELEASE_BLOB || !/^[0-9a-f]{64}$/.test(file.blake3))
		throw new Error('Invalid release file');
	const response = await fetch(`${base}/v1/public/${file.blake3}`, {credentials: 'omit', redirect: 'error'});
	if (!response.ok || !response.body) throw new Error('Release file unavailable');
	const reader = response.body.getReader();
	const bytes = new Uint8Array(file.size);
	let offset = 0;
	for (;;) {
		const {done, value} = await reader.read();
		if (done) break;
		if (offset + value.length > bytes.length) {
			await reader.cancel();
			throw new Error('Oversized release file');
		}
		bytes.set(value, offset);
		offset += value.length;
	}
	if (offset !== bytes.length) throw new Error('Incomplete release file');
	const blob = new Blob([bytes], {type: 'application/octet-stream'});
	if ((await digest(blob)) !== file.blake3) throw new Error('Invalid release file hash');
	return blob;
}
