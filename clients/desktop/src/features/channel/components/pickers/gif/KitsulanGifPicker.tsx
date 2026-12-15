// SPDX-License-Identifier: AGPL-3.0-or-later

import Accessibility from '@app/features/accessibility/state/Accessibility';
import {useFilteredMemes} from '@app/features/channel/components/pickers/memes/useFilteredMemes';
import type {Gif} from '@app/features/expressions/commands/GifCommands';
import FavoriteMemes from '@app/features/expressions/state/FavoriteMemes';
import {ComponentBus} from '@app/features/platform/utils/ComponentBus';
import {linkApi} from '@app/kitsulan/links/ShortLinks';
import type {GifProvider, GifResult} from '@kitsulan/proto/kitsulan/message/v1/message_pb';
import {useLingui} from '@lingui/react/macro';
import {observer} from 'mobx-react-lite';
import {useEffect, useState} from 'react';
import styles from './KitsulanGifPicker.module.css';

type Result = Pick<GifResult, 'id' | 'url' | 'preview' | 'title' | 'width' | 'height'>;
type GiphyItem = {id: string; title: string; url: string; images: {fixed_height: {url: string; width: string; height: string}}};

async function search(source: GifProvider, query: string, locale: string, signal: AbortSignal): Promise<Array<Result>> {
	if (source.id !== 'giphy') {
		return (await linkApi().message.searchGifs({provider: source.id, query, locale}, {signal})).gifs;
	}
	const params = new URLSearchParams({api_key: source.clientKey, limit: '24', rating: 'pg-13'});
	if (query) {
		params.set('q', query);
		params.set('lang', locale.split('-')[0]);
	}
	const response = await fetch(`https://api.giphy.com/v1/gifs/${query ? 'search' : 'trending'}?${params}`, {
		signal, credentials: 'omit', cache: 'no-store', referrerPolicy: 'no-referrer',
	});
	if (!response.ok) throw new Error('GIPHY unavailable');
	const {data} = (await response.json()) as {data: Array<GiphyItem>};
	return data.map(({id, title, url, images: {fixed_height: image}}) => ({
		id, title, url, preview: image.url, width: Number(image.width), height: Number(image.height),
	}));
}

export const GifPicker = observer(({onClose, selectGif}: {onClose?: () => void; selectGif?: (gif: Gif) => void}) => {
	const {t, i18n} = useLingui();
	const [sources, setSources] = useState<Array<GifProvider>>([]);
	const [provider, setProvider] = useState('local');
	const [term, setTerm] = useState('');
	const [results, setResults] = useState<Array<Result>>([]);
	const [status, setStatus] = useState<'ready' | 'loading' | 'error'>('ready');
	const [retry, setRetry] = useState(0);
	const [missing, setMissing] = useState(false);
	const local = useFilteredMemes(FavoriteMemes.memes, 'gif', term.trim());
	const source = sources.find((s) => s.id === provider);
	const locale = i18n.locale;

	useEffect(() => {
		if (selectGif) return;
		const controller = new AbortController();
		const {signal} = controller;
		void linkApi().message.listGifProviders({}, {signal}).then(({providers}) => {
			if (!signal.aborted) {
				setSources(providers);
				setResults([]);
				setMissing(false);
				setProvider((id) => providers.some((s) => s.id === id) ? id : 'local');
			}
		}).catch(() => { if (!signal.aborted) setMissing(true); });
		return () => controller.abort();
	}, [retry, selectGif]);

	useEffect(() => {
		if (!source) return;
		const controller = new AbortController();
		const {signal} = controller;
		setStatus('loading');
		const timer = setTimeout(() => {
			void search(source, term.trim(), locale, signal).then((rows) => {
				if (!signal.aborted) {
					setResults(rows);
					setStatus('ready');
				}
			}).catch(() => { if (!signal.aborted) setStatus('error'); });
		}, 300);
		return () => {
			clearTimeout(timer);
			controller.abort();
		};
	}, [source, term, locale]);

	return (
		<div className={styles.picker}>
			<div className={styles.controls}>
				<select aria-label={t`GIF source`} value={provider} onChange={(event) => {
					setTerm('');
					setResults([]);
					setProvider(event.target.value);
				}}>
					<option value="local">{t`My GIFs`}</option>
					{sources.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
				</select>
				<input type="search" maxLength={128} placeholder={t`Search GIFs`} aria-label={t`Search GIFs`}
					value={term} onChange={(event) => {setTerm(event.target.value); setResults([]);}} />
			</div>
			{source?.id === 'giphy' && <strong>Powered By GIPHY</strong>}
			{source?.id === 'klipy' && <strong>Powered by KLIPY</strong>}
			{(missing || (source && status === 'error')) &&
				<button type="button" className={styles.retry} onClick={() => setRetry((v) => v + 1)}>
					{t`GIF service unavailable. Try again`}
				</button>}
			{source && status === 'loading' ? <p role="status">{t`Loading GIFs…`}</p> :
				(source ? status === 'ready' && !results.length : !local.length) &&
				<p role="status">{!source && !term ? t`Save a GIF from a message to find it here.` : t`No GIFs found`}</p>}
			<div className={styles.grid}>
				{!source ? local.map((meme) => (
					<button type="button" key={meme.id} title={meme.name} onClick={() => {
						if (selectGif) {
							selectGif({
								id: meme.id, title: meme.name, provider: 'local', slug: '', url: meme.url, src: meme.url,
								proxy_src: meme.url, width: meme.width ?? 0, height: meme.height ?? 0, media: {},
							});
						} else {
							ComponentBus.dispatch('FAVORITE_MEME_SELECT', {meme, autoSend: true});
						}
						onClose?.();
					}}>
						<img className={meme.hiddenPreview ? styles.hiddenPreview : undefined} src={meme.url} alt={meme.altText || meme.name} loading="lazy" />
					</button>
				)) : status === 'ready' && results.map((item, index) => (
					<button type="button" key={`${item.id}:${index}`} title={item.title} onClick={(event) => {
						ComponentBus.dispatch('GIF_SELECT', {
							gif: {...item, provider: source.id, src: item.preview, proxy_src: item.preview, media: {}},
							autoSend: Accessibility.autoSendKlipyGifs && !event.shiftKey,
						});
						onClose?.();
					}}>
						<img src={item.preview} alt={item.title || 'GIF'} loading="lazy" referrerPolicy="no-referrer" />
					</button>
				))}
			</div>
		</div>
	);
});
