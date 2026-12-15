// SPDX-License-Identifier: AGPL-3.0-or-later
import {type CallSession, FrameCrypto} from '@pkgs/kitsulan_e2e/kitsulan_e2e';

// Кадр превью живёт отдельно от RTP. Свой ключ на каждый пакет, подпись
// подключения через тот же FrameCrypto, что и у медиадорожек.
const magic = new TextEncoder().encode('KLP1');
const header = magic.length + 32;

export async function previewPacket(
	session: CallSession,
	streamKey: string,
	sender: bigint,
	data: Uint8Array,
	seal: boolean,
): Promise<Uint8Array> {
	if (!seal && (data.length <= header || !magic.every((byte, i) => byte === data[i]))) {
		throw new Error('Invalid preview packet');
	}
	const salt = seal ? crypto.getRandomValues(new Uint8Array(32)) : data.slice(magic.length, header);
	const epoch = session.epoch();
	const privateKey = session.privateKey();
	const frames = new FrameCrypto(session.userId, privateKey);
	privateKey.fill(0);
	const secret = epoch.key;
	try {
		const base = await crypto.subtle.importKey('raw', secret.slice(), 'HKDF', false, ['deriveBits']);
		const info = new TextEncoder().encode('KitsuLAN/stream-preview/v1/' + streamKey);
		const bits = await crypto.subtle.deriveBits({name: 'HKDF', hash: 'SHA-256', salt, info}, base, 256);
		const key = new Uint8Array(bits);
		try {
			frames.addEpoch(epoch.epoch, epoch.hash, key, epoch.participants);
		} finally {
			key.fill(0);
		}
		if (!seal) return frames.decrypt(sender, 0, data.subarray(header));
		const packet = frames.encrypt(0, data, 0);
		const out = new Uint8Array(header + packet.length);
		out.set(magic);
		out.set(salt, magic.length);
		out.set(packet, header);
		return out;
	} finally {
		secret.fill(0);
		epoch.free();
		frames.free();
	}
}
