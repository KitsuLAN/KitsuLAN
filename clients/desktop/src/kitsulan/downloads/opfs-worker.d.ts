// SPDX-License-Identifier: AGPL-3.0-or-later
// Синхронный доступ к файлу OPFS — есть только в выделенном воркере (lib.webworker). Проект
// собирается с lib.dom, а воркеры описываются своими объявлениями (см. `src/types/worker-globals.d.ts`).

interface FileSystemReadWriteOptions {
	at?: number;
}

interface FileSystemSyncAccessHandle {
	close(): void;
	flush(): void;
	getSize(): number;
	read(buffer: AllowSharedBufferSource, options?: FileSystemReadWriteOptions): number;
	truncate(newSize: number): void;
	write(buffer: AllowSharedBufferSource, options?: FileSystemReadWriteOptions): number;
}

interface FileSystemFileHandle {
	createSyncAccessHandle(): Promise<FileSystemSyncAccessHandle>;
}
