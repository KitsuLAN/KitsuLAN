// SPDX-License-Identifier: AGPL-3.0-or-later
// Раскладка клиента данными (Ш5.4в3, Р71, Р163–Р165): дерево регионов, которое описывает файл KDL
// (`docs/contracts/layout.md`). Модуль без React: те же типы и решатель потом повторит GPUI.

/** Где в файле узел или ошибка: строка и столбец с единицы. */
export interface LayoutPosition {
	readonly line: number;
	readonly column: number;
}

/** Размеры — в пикселях при масштабе 100 %: отрисовщик переводит их в rem, масштаб их тянет. */
export interface LayoutSizes {
	readonly width: number | null;
	readonly height: number | null;
	/** Вес в остатке места; ни `width`, ни `flex` — по содержимому. */
	readonly flex: number | null;
	readonly minWidth: number | null;
	readonly maxWidth: number | null;
	readonly minHeight: number | null;
	readonly maxHeight: number | null;
	/** Узел пропадает, если окно уже. */
	readonly hideBelow: number | null;
}

export interface ContainerNode extends LayoutSizes {
	readonly kind: 'row' | 'column';
	readonly children: ReadonlyArray<LayoutNode>;
	readonly at: LayoutPosition | null;
}

/** Экраны по маршруту (телефон): виден один, его выбирает клиент по имени. */
export interface ScreensNode {
	readonly kind: 'screens';
	readonly screens: ReadonlyArray<{readonly name: string; readonly node: LayoutNode}>;
	readonly at: LayoutPosition | null;
}

/** Регион — компонент из реестра уровня. */
export interface RegionNode extends LayoutSizes {
	readonly kind: 'region';
	readonly region: string;
	/** Ключ сдвигов ширины, которые задал человек; по умолчанию — имя региона. */
	readonly id: string;
	/** Человек тянет ширину ручкой; нужен `width`. */
	readonly resizable: boolean;
	readonly at: LayoutPosition | null;
}

export type LayoutNode = ContainerNode | ScreensNode | RegionNode;

export type FormFactor = 'desktop' | 'phone';

/** Уровень раскладки (Р164): верхнее окно оболочки или окно аккаунта. */
export type LayoutLevel = 'shell' | 'window';

export interface LevelLayout {
	readonly desktop: LayoutNode;
	/** Нет — на телефоне тот же `desktop`. */
	readonly phone: LayoutNode | null;
}

export interface LayoutDocument {
	readonly version: 1;
	readonly window: LevelLayout;
	/** Нет — встроенная раскладка оболочки (Р176). */
	readonly shell: LevelLayout | null;
}

/**
 * Что не так с файлом. Текст — дело интерфейса по `code`; `detail` — имя узла, свойства или
 * сообщение разборщика KDL.
 */
export interface LayoutProblem {
	readonly severity: 'error' | 'warning';
	readonly code: LayoutProblemCode;
	readonly detail: string;
	readonly at: LayoutPosition | null;
}

export type LayoutProblemCode =
	/** Не KDL v2. */
	| 'syntax'
	/** `true`, `false`, `null` без `#` — синтаксис KDL v1. */
	| 'v1-keyword'
	/** Нет `layout version=1` или версия другая. */
	| 'version'
	| 'missing-section'
	| 'unknown-section'
	/** В `desktop`, `phone`, `screen` — ровно один узел. */
	| 'variant'
	| 'unknown-region'
	| 'unknown-property'
	/** Размер поперёк оси родителя: в `row` — высота, в `column` — ширина; пропускается. */
	| 'cross-axis'
	| 'bad-value'
	/** И `width`, и `flex` на одном узле. */
	| 'size-conflict'
	/** У региона нет детей, у `row` и `column` — есть. */
	| 'children'
	| 'missing-region'
	| 'duplicate-id'
	| 'resizable-needs-width'
	| 'screen-name';
