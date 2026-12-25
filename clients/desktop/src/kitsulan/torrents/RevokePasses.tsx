// SPDX-License-Identifier: AGPL-3.0-or-later
import {ConfirmModal} from '@app/features/app/components/dialogs/ConfirmModal';
import RuntimeConfig from '@app/features/app/state/RuntimeConfig';
import SessionManager from '@app/features/platform/state/AuthSession';
import {Button} from '@app/features/ui/button/Button';
import {modal, push, pushAfterBottomSheetClose} from '@app/features/ui/commands/ModalCommands';
import * as ToastCommands from '@app/features/ui/commands/ToastCommands';
import {createKitsulanApi} from '@app/kitsulan/rpc/KitsulanApi';
import type {I18n} from '@lingui/core';
import {msg} from '@lingui/core/macro';
import {useEffect, useState} from 'react';

export const MY_PASSES = msg`Revoke my torrent passes`;
export const THEIR_PASSES = msg`Revoke member’s torrent passes`;
const GUILD = msg`All existing torrent passes for this member in this community will stop working. This will not disconnect existing peer connections or prevent new passes.`;
const DIRECT = msg`Revoke all your torrent passes for this conversation? Existing peer connections will remain active.`;
const REVOKE = msg`Revoke passes`;
const PENDING = msg`Revocation queued. The storage node has not confirmed it yet.`;
const DONE = msg`Torrent passes revoked.`;
const FAILED = msg`Could not revoke torrent passes.`;

type Target = {guildId: string; userId?: string} | {channelId: string};
type Request = {guildId: bigint; userId: bigint} | {channelId: bigint};
type Pass = {resource: string; webBlocked: boolean; pending: boolean; expiresAtMs: bigint};
const ONE = msg`Revoke this torrent pass?`;
const ONLY_PEERS = msg`Tracker only`;
const WEB = msg`Tracker and web seed`;
const WAITING = msg`Waiting for the storage node`;
const MORE = msg`Show more passes`;
const EMPTY = msg`No active torrent passes.`;
const LOAD = msg`Loading torrent passes…`;
const ERROR = msg`Could not load torrent passes.`;
const NOTE = msg`Choose a content hash to revoke its pass across this conversation or community. Existing peer connections will remain active.`;

function PassList({i18n, request}: {i18n: I18n; request: Request}) {
	const [passes, setPasses] = useState<Pass[]>([]);
	const [cursor, setCursor] = useState('');
	const [next, setNext] = useState('');
	const [loading, setLoading] = useState(true);
	const [failed, setFailed] = useState(false);
	useEffect(() => {
		let active = true;
		setLoading(true);
		setFailed(false);
		const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
		api.message
			.listSwarmPasses({...request, afterResource: cursor})
			.then((page) => {
				if (!active) return;
				setPasses((previous) => (cursor ? [...previous, ...page.passes] : page.passes));
				setNext(page.nextResource);
			})
			.catch(() => {
				if (active) setFailed(true);
			})
			.finally(() => {
				if (active) setLoading(false);
			});
		return () => {
			active = false;
		};
	}, [cursor, request]);
	const choose = (resource: string) =>
		push(
			modal(() => (
				<ConfirmModal
					title={i18n._(ONE)}
					description={<span style={{overflowWrap: 'anywhere'}}>{resource}</span>}
					primaryVariant="danger"
					primaryText={i18n._(REVOKE)}
					onPrimary={async () => {
						try {
							const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
							const {pending} = await api.message.revokeSwarmPass({...request, resource});
							setPasses((previous) => previous.filter((p) => p.resource !== resource));
							if (pending) ToastCommands.error(i18n._(PENDING));
							else ToastCommands.success(i18n._(DONE));
						} catch {
							ToastCommands.error(i18n._(FAILED));
						}
					}}
				/>
			)),
		);
	return (
		<div style={{display: 'grid', gap: 12, minWidth: 0}}>
			{passes.length > 0 && i18n._(NOTE)}
			{passes.map((pass) => (
				<div key={pass.resource} style={{display: 'grid', gap: 4, minWidth: 0}}>
					<code style={{overflowWrap: 'anywhere'}}>{pass.resource}</code>
					<span>
						{i18n._(pass.pending ? WAITING : pass.webBlocked || pass.resource.startsWith('btih:') ? ONLY_PEERS : WEB)}
						{pass.expiresAtMs > 0n && ' · ' + new Date(Number(pass.expiresAtMs)).toLocaleString(i18n.locale)}
					</span>
					<Button variant="secondary" onClick={() => choose(pass.resource)}>
						{i18n._(ONE)}
					</Button>
				</div>
			))}
			{loading ? (
				i18n._(LOAD)
			) : failed ? (
				i18n._(ERROR)
			) : next ? (
				<Button variant="secondary" onClick={() => setCursor(next)}>
					{i18n._(MORE)}
				</Button>
			) : (
				!passes.length && i18n._(EMPTY)
			)}
		</div>
	);
}

export function revokePasses(i18n: I18n, close: () => void, target: Target): void {
	const guild = 'guildId' in target;
	const request = guild
		? {guildId: BigInt(target.guildId), userId: BigInt(target.userId ?? '0')}
		: {channelId: BigInt(target.channelId)};
	const other = guild && Boolean(target.userId);
	const all = modal(() => (
		<ConfirmModal
			title={i18n._(other ? THEIR_PASSES : MY_PASSES)}
			description={i18n._(guild ? GUILD : DIRECT)}
			primaryVariant="danger"
			primaryText={i18n._(REVOKE)}
			onPrimary={async () => {
				try {
					const api = createKitsulanApi(RuntimeConfig.apiEndpoint, () => SessionManager.token);
					const {pending} = await api.message.revokeSwarmPasses(request);
					if (pending) ToastCommands.error(i18n._(PENDING));
					else ToastCommands.success(i18n._(DONE));
				} catch {
					ToastCommands.error(i18n._(FAILED));
				}
			}}
		/>
	));
	pushAfterBottomSheetClose(
		close,
		other
			? all
			: modal(() => (
					<ConfirmModal
						title={i18n._(MY_PASSES)}
						description={<PassList i18n={i18n} request={request} />}
						primaryText={i18n._(msg`Revoke all torrent passes…`)}
						primaryVariant="danger"
						onPrimary={() => push(all)}
					/>
				)),
	);
}
