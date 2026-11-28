// SPDX-License-Identifier: AGPL-3.0-or-later
// Строка под большим файлом (Ш6г, Р230): держит ли сервер копию и у кого ещё есть файл — «На сервере
// до 5 дек. · и ещё у 3 человек», «Закреплено на сервере». Копию сервер отпустил — файл в рое, и
// «Скачать» собирает его оттуда (Ш6д): «В рое · есть у 2 человек», «Собирается из роя: 42 %»,
// «В рое · ждёт раздающих».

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
// Пока копия на узле, раздаёт он сам: «раздающих нет» читалось бы как мёртвая ссылка — поэтому
// участники упоминаются, только когда файл есть и у них.
const ALSO_WITH = msg({
	message: 'also with {count, plural, one {# person} other {# people}}',
	comment: 'Under a large attachment the instance (server) still keeps: how many people seed it in the torrent swarm too.',
});
const WITH = msg({
	message: 'with {count, plural, one {# person} other {# people}}',
	comment: 'Under a large attachment the instance (server) let go: how many people seed it in the torrent swarm.',
});
const WAITING = msg({
	message: 'waiting for seeders',
	comment: 'Under a large attachment the instance (server) let go: nobody seeds it now; it downloads once someone does.',
});

interface NodeCopyLineProps {
	readonly attachment: {readonly url: string | null};
	readonly message: Message | undefined;
	readonly className: string;
}

export const NodeCopyLine = observer(({attachment, message, className}: NodeCopyLineProps) => {
	const {i18n} = useLingui();
	const copy = message === undefined ? undefined : nodeCopyOf(message.id, attachment.url);
	if (copy === undefined) return null;
	const status = swarmStatusOf(attachment.url);
	const date = new Date(copy.nodeUntilMs).toLocaleDateString(getFormattingLocale(), {day: 'numeric', month: 'short'});
	if (status?.gathering != null) {
		return (
			<p className={className} data-flx="kitsulan.node-copy-line">
				{i18n._(GATHERING, {percent: Math.floor(status.gathering * 100)})}
			</p>
		);
	}
	const where =
		status?.onNode === false
			? i18n._(IN_SWARM)
			: copy.pinned
				? i18n._(NODE_PINNED)
				: copy.nodeUntilMs > Date.now()
					? i18n._(NODE_UNTIL, {date})
					: i18n._(NODE_KEPT);
	const count = status?.seeders ?? 0;
	const seeding =
		status?.onNode === false
			? i18n._(count > 0 ? WITH : WAITING, {count})
			: count > 0
				? i18n._(ALSO_WITH, {count})
				: null;
	return (
		<p className={className} data-flx="kitsulan.node-copy-line">
			{seeding === null ? where : `${where} · ${seeding}`}
		</p>
	);
});
