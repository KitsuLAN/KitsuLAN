// SPDX-License-Identifier: AGPL-3.0-or-later
// Сетка блоков страницы (Р116, Р170): главная инстанса и лобби сообщества — одна модель `page.v1`.
// Общие виды — текст, ссылки, встроенная страница — сетка рисует сама; виды места (закрепы главной,
// живые каналы и участники лобби) рисует `renderKind` места, а `decorate` добавляет вокруг блока
// своё (подпись и «Понятно» для новичков на главной).

import {openExternalUrlWithWarning} from '@app/features/messaging/utils/ExternalLinkUtils';
import {SafeMarkdown} from '@app/features/messaging/components/markdown';
import {EmbedBlockView} from '@app/kitsulan/page/EmbedBlock';
import styles from '@app/kitsulan/page/PageGrid.module.css';
import {type Block, BlockWidth, type LinksBlock} from '@kitsulan/proto/kitsulan/page/v1/page_pb';
import {observer} from 'mobx-react-lite';
import type {ReactNode} from 'react';

/** Что место добавляет вокруг блока. */
export interface BlockDecoration {
	readonly className?: string;
	readonly before?: ReactNode;
	readonly after?: ReactNode;
}

interface PageGridProps {
	readonly blocks: ReadonlyArray<Block>;
	/** Вид блока, который знает только место; `undefined` — общий вид или неизвестный. */
	readonly renderKind?: (block: Block) => ReactNode | undefined;
	readonly decorate?: (block: Block, index: number) => BlockDecoration;
}

const Links = ({links}: {links: LinksBlock}) => (
	<ul className={styles.links}>
		{links.links.map((link) => (
			<li key={`${link.title}:${link.url}`}>
				<button type="button" className={styles.link} onClick={() => openExternalUrlWithWarning(link.url)}>
					{link.title}
				</button>
			</li>
		))}
	</ul>
);

function commonKind(block: Block): ReactNode {
	const kind = block.kind;
	switch (kind.case) {
		case 'text':
			return (
				<div className={styles.text}>
					<SafeMarkdown content={kind.value.markdown} />
				</div>
			);
		case 'links':
			return <Links links={kind.value} />;
		case 'embed':
			return <EmbedBlockView blockId={block.id} embed={kind.value} />;
		default:
			// Вид из новой схемы или чужого места — пропуск, а не ошибка (§ 3 контракта).
			return null;
	}
}

export const PageGrid = observer(({blocks, renderKind, decorate}: PageGridProps) => (
	<div className={styles.grid}>
		{blocks.map((block, index) => {
			const decoration = decorate?.(block, index) ?? {};
			return (
				<section
					key={block.id.toString()}
					className={[
						styles.block,
						block.width === BlockWidth.HALF ? styles.half : styles.full,
						decoration.className ?? '',
					].join(' ')}
				>
					{decoration.before}
					{renderKind?.(block) ?? commonKind(block)}
					{decoration.after}
				</section>
			);
		})}
	</div>
));
