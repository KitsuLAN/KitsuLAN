// SPDX-License-Identifier: AGPL-3.0-or-later
// Слоты регионов (Ш5.4в3): хозяина региона рисует дерево раскладки, а содержимое приходит порталом из
// глубины маршрута — варианты сообщества и личных Fluxer решают, что показать в колонке каналов, и
// отдают это в регион, не зная, где он стоит. Портал сохраняет контекст React и маршрутизатора.
// Пустой регион (вариант без колонки каналов) прячется.

import {makeAutoObservable} from 'mobx';
import {observer} from 'mobx-react-lite';
import {type CSSProperties, type ReactNode, useCallback, useEffect} from 'react';
import {createPortal} from 'react-dom';

class Slots {
	readonly hosts = new Map<string, HTMLElement>();
	readonly fills = new Map<string, number>();

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	host(region: string): HTMLElement | undefined {
		return this.hosts.get(region);
	}

	filled(region: string): boolean {
		return (this.fills.get(region) ?? 0) > 0;
	}

	attach(region: string, element: HTMLElement | null): void {
		if (element === null) this.hosts.delete(region);
		else this.hosts.set(region, element);
	}

	fill(region: string, delta: 1 | -1): void {
		this.fills.set(region, (this.fills.get(region) ?? 0) + delta);
	}
}

const slots = new Slots();

/** Есть ли в регионе содержимое из слота. */
export function regionFilled(region: string): boolean {
	return slots.filled(region);
}

/**
 * Хозяин региона в дереве раскладки; без содержимого — пустой. `ref` устойчивый: новый на каждой
 * отрисовке на миг снял бы хозяина, и содержимое портала пересоздалось бы с потерей состояния.
 */
export function RegionHost({region, className, style}: {region: string; className?: string; style?: CSSProperties}) {
	const ref = useCallback((element: HTMLDivElement | null) => slots.attach(region, element), [region]);
	return <div ref={ref} className={className} style={style} data-kitsulan-slot={region} />;
}

/** Содержимое для региона — из любой глубины дерева React. */
export const RegionSlot = observer(({region, children}: {region: string; children: ReactNode}) => {
	useEffect(() => {
		slots.fill(region, 1);
		return () => slots.fill(region, -1);
	}, [region]);
	const host = slots.host(region);
	return host === undefined ? null : createPortal(children, host);
});
