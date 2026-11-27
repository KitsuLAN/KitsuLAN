// SPDX-License-Identifier: AGPL-3.0-or-later

/** Буквы значка без картинки: первые буквы двух первых слов. */
export function initials(name: string): string {
	return name
		.trim()
		.split(/\s+/)
		.slice(0, 2)
		.map((word) => word[0]?.toUpperCase() ?? '')
		.join('');
}
