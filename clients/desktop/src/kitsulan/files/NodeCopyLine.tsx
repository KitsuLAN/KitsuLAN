// SPDX-License-Identifier: AGPL-3.0-or-later
// Число раздающих относится к торренту с именем этого вложения.
import type {Message} from '@app/features/messaging/models/MessagingMessage';
import {getFormattingLocale} from '@app/features/user/utils/LocaleUtils';
import {nodeCopyOf, swarmStatusOf} from '@app/kitsulan/files/NodeCopies';
import {msg} from '@lingui/core/macro';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';

const NODE_UNTIL = msg({
	message: 'On the instance until {date}',
	comment: 'Under a large attachment: the instance (server) keeps a copy at least until this date.',
});
const NODE_KEPT = msg({
	message: 'On the instance',
	comment: 'Under a large attachment: its term is over, but the instance (server) still keeps a copy.',
});
const NODE_PINNED = msg({
	message: 'Pinned on the instance',
	comment: 'Under a large attachment: the instance admin pinned it, the instance (server) keeps it for good.',
});
const IN_SWARM = msg({
	message: 'In the swarm',
	comment: 'Under a large attachment: the instance (server) let its copy go; downloading gathers it from the people who seed it.',
});
const GATHERING = msg({
	message: 'Gathering from the swarm: {percent} %',
	comment: 'Under a large attachment: the instance (server) is gathering the file back from the torrent swarm.',
});
const SEEDERS = msg`Torrent seeders: {count}`;
const OTHER_NAME = msg`No seeders for this torrent. The file is seeded under another name.`;
const WAITING = msg({
	message: 'waiting for seeders',
	comment: 'Under a large attachment the instance (server) let go: nobody seeds it now; it downloads once someone does.',
});

interface NodeCopyLineProps {
	readonly attachment: {readonly url: string | null; readonly filename: string};
	readonly message: Message | undefined;
	readonly className: string;
}

export const NodeCopyLine = observer(({attachment, message, className}: NodeCopyLineProps) => {
	const {i18n} = useLingui();
	const copy = message === undefined ? undefined : nodeCopyOf(message.id, attachment.url);
	if (copy === undefined) return null;
	const status = swarmStatusOf(attachment.url, attachment.filename);
	const date = new Date(copy.nodeUntilMs).toLocaleDateString(getFormattingLocale(), {day: 'numeric', month: 'short'});
	const where =
		status?.gathering != null
			? i18n._(GATHERING, {percent: Math.floor(status.gathering * 100)})
			: status?.onNode === false
				? i18n._(IN_SWARM)
				: copy.pinned
					? i18n._(NODE_PINNED)
					: copy.nodeUntilMs > Date.now()
						? i18n._(NODE_UNTIL, {date})
						: i18n._(NODE_KEPT);
	let seeding: string | null = null;
	if (status?.torrentSeeders != null && status.torrentSeeders > 0) {
		seeding = i18n._(SEEDERS, {count: status.torrentSeeders});
	} else if (status?.torrentSeeders === 0 && status.seeders > 0) {
		seeding = i18n._(OTHER_NAME);
	} else if (status?.onNode === false && status.seeders === 0 && status.gathering == null) {
		seeding = i18n._(WAITING);
	}
	return (
		<p className={className} data-flx="kitsulan.node-copy-line">
			{seeding === null ? where : `${where} · ${seeding}`}
		</p>
	);
});
