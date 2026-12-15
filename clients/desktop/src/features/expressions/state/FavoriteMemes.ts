// SPDX-License-Identifier: AGPL-3.0-or-later

import {ResettableStates} from '@app/features/app/state/ResettableStates';
import {FavoriteMeme, type FavoriteMemeWire} from '@app/features/expressions/models/FavoriteMeme';
import {makeAutoObservable} from 'mobx';

let revision = 0;
let renewal: ReturnType<typeof setTimeout> | undefined;

class FavoriteMemes {
	async refresh(): Promise<void> {
		const request = ++revision;
		clearTimeout(renewal);
		let delay = 45 * 60_000;
		try {
			const {listSavedMedia} = await import('@app/features/expressions/commands/FavoriteMemeCommands');
			if (request !== revision) return;
			const items = await listSavedMedia();
			if (request === revision) this.loadFavoriteMemes(items);
		} catch {
			delay = 60_000;
		}
		if (request === revision) renewal = setTimeout(() => void this.refresh(), delay);
	}

	memes: ReadonlyArray<FavoriteMeme> = [];
	fetched: boolean = false;

	constructor() {
		makeAutoObservable(this, {}, {autoBind: true});
	}

	loadFavoriteMemes(favoriteMemes: ReadonlyArray<FavoriteMemeWire>): void {
		this.memes = Object.freeze((favoriteMemes || []).map((meme) => new FavoriteMeme(meme)));
		this.fetched = true;
	}

	reset(): void {
		revision++;
		clearTimeout(renewal);
		this.memes = [];
		this.fetched = false;
	}

	createMeme(meme: FavoriteMemeWire): void {
		this.memes = Object.freeze([new FavoriteMeme(meme), ...this.memes]);
	}

	updateMeme(meme: FavoriteMemeWire): void {
		const index = this.memes.findIndex((m) => m.id === meme.id);
		if (index === -1) return;
		this.memes = Object.freeze([...this.memes.slice(0, index), new FavoriteMeme(meme), ...this.memes.slice(index + 1)]);
	}

	deleteMeme(memeId: string): void {
		this.memes = Object.freeze(this.memes.filter((meme) => meme.id !== memeId));
	}

	getAllMemes(): ReadonlyArray<FavoriteMeme> {
		return this.memes;
	}
}

const favoriteMemes = new FavoriteMemes();

ResettableStates.register(favoriteMemes, () => favoriteMemes.reset());

export default favoriteMemes;
