// SPDX-License-Identifier: AGPL-3.0-or-later
// Временный знак KitsuLAN — лисья голова (Fluxer рисовал здесь свой знак).

import {msg} from '@lingui/core/macro';
import type React from 'react';

export const APPLICATION_ICON_DESCRIPTOR = msg({
	message: '{productName} application icon',
	comment: 'Accessible label for the application icon.',
});

export const AppIconMark = (props: React.SVGProps<SVGSVGElement>) => (
	<svg
		xmlns="http://www.w3.org/2000/svg"
		viewBox="0 0 512 512"
		role="img"
		data-flx="ui.icons.fluxer-icon.img"
		{...props}
	>
		<rect fill="var(--brand-primary)" height={512} rx={256} width={512} data-flx="ui.icons.fluxer-icon.rect" />
		<path
			fill="var(--brand-primary-fill)"
			fillRule="evenodd"
			d="M136 132 204 228h104l68-96 20 138-140 126-140-126Zm52 148 38 20h-38Zm136 0-38 20h38Z"
			data-flx="ui.icons.fluxer-icon.path"
		/>
	</svg>
);
