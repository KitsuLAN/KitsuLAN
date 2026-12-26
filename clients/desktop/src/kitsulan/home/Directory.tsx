// SPDX-License-Identifier: AGPL-3.0-or-later
import {selectGuild} from '@app/features/navigation/commands/NavigationCommands';
import {Button} from '@app/features/ui/button/Button';
import {mailText as t} from '@app/kitsulan/auth/Email';
import {homeApi} from '@app/kitsulan/home/HomeStore';
import {kitsulanError} from '@app/kitsulan/rpc/KitsulanApi';
import {ErrorReason} from '@kitsulan/proto/kitsulan/common/v1/common_pb';
import {ChannelKind} from '@kitsulan/proto/kitsulan/guild/v1/guild_pb';
import {
	type DirectoryChannel,
	type DirectoryCard,
	DirectoryStatus as Status,
	DirectoryView as View,
} from '@kitsulan/proto/kitsulan/home/v1/home_pb';
import {Code, ConnectError} from '@connectrpc/connect';
import {useEffect, useState} from 'react';
import styles from './Directory.module.css';
import {DirectoryPeers} from './DirectoryPeers';

import {categories} from './DirectoryCategories';
function Category({
	value,
	onChange,
	all = false,
	disabled,
}: {
	value: string;
	onChange: (s: string) => void;
	all?: boolean;
	disabled?: boolean;
}) {
	return (
		<select
			disabled={disabled}
			value={value}
			aria-label={t('Категория', 'Category')}
			onChange={(e) => onChange(e.target.value)}
		>
			{all && <option value="">{t('Все категории', 'All categories')}</option>}
			{Array.from(categories(t), ([key, name]) => (
				<option key={key} value={key}>
					{name}
				</option>
			))}
		</select>
	);
}
const languagePattern = '[a-zA-Z]{2,3}(-[a-zA-Z]{2})?';
type Run = (job: () => Promise<unknown>, listingId?: bigint) => Promise<boolean>;
function channelLabel(channel: DirectoryChannel) {
	const kind =
		channel.kind === ChannelKind.VOICE
			? t('Голосовой', 'Voice')
			: channel.kind === ChannelKind.NEWS
				? t('Новости', 'News')
				: t('Текстовый', 'Text');
	return kind + ' · ' + channel.name;
}

function Application({
	card,
	run,
	busy,
	paused,
	close,
}: {
	card: DirectoryCard;
	run: Run;
	busy: boolean;
	paused: boolean;
	close: () => void;
}) {
	const [channels, setChannels] = useState<DirectoryChannel[]>();
	const [previewId, setPreviewId] = useState(card.preview?.channelId ?? 0n);
	useEffect(() => {
		let active = true;
		homeApi().home.listDirectoryChannels({guildId: card.guildId}).then(
			(result) => {
				if (active) setChannels(result.channels);
			},
			() => {
				if (active) setError(t('Не удалось получить каналы. Откройте форму ещё раз.', 'Could not load channels. Reopen the form.'));
			},
		);
		return () => {
			active = false;
		};
	}, [card.guildId]);
	const preview = channels?.find((ch) => ch.channelId === previewId);
	const [shareWithPartners, setShare] = useState(card.details?.shareWithPartners ?? false);
	const [category, setCategory] = useState(card.details?.category ?? 'gaming');
	const [language, setLanguage] = useState(card.details?.language ?? t('ru', 'en'));
	const [tags, setTags] = useState(card.details?.tags.join(', ') ?? '');
	const [description, setDescription] = useState(card.details?.description ?? '');
	const [error, setError] = useState('');
	async function submit() {
		if (paused || busy || !channels || (previewId !== 0n && !preview)) return;
		const values = tags
			.split(',')
			.map((s) => s.trim().toLowerCase())
			.filter(Boolean);
		if (
			values.length > 10 ||
			new Set(values).size !== values.length ||
			values.some((v) => v.length < 2 || v.length > 30) ||
			description.trim().length < 10
		) {
			setError(
				t(
					'Проверьте длину описания и тегов. Теги не должны повторяться.',
					'Check description and tag lengths. Tags must be unique.',
				),
			);
			return;
		}
		setError('');
		if (
			await run(() =>
				homeApi().home.submitDirectory({
					guildId: card.guildId,
					version: card.version,
					preview,
					details: {description, category, language, tags: values, shareWithPartners},
				}),
			)
		)
			close();
	}
	return (
		<form
			className={styles.form}
			onSubmit={(e) => {
				e.preventDefault();
				void submit();
			}}
		>
			<p>
				{t(
					'После одобрения все пользователи инстанса смогут вступить без приглашения. Повторная заявка снимает публикацию до нового одобрения.',
					'Once approved, instance users can join without an invite. Resubmitting hides the listing until approved again.',
				)}
			</p>
			<label>
				{t('Описание, 10–300 символов', 'Description, 10–300 characters')}
				<textarea
					required
					minLength={10}
					maxLength={300}
					rows={3}
					value={description}
					onChange={(e) => setDescription(e.target.value)}
				/>
			</label>
			<div className={styles.fields}>
				<label>
					{t('Категория', 'Category')}
					<Category value={category} onChange={setCategory} />
				</label>
				<label>
					{t('Язык, например ru или en-US', 'Language, e.g. en or en-US')}
					<input
						required
						maxLength={6}
						pattern={languagePattern}
						value={language}
						onChange={(e) => setLanguage(e.target.value)}
					/>
				</label>
			</div>
			<label>
				{t('До 10 тегов через запятую, по 2–30 символов', 'Up to 10 comma-separated tags, 2–30 characters each')}
				<input maxLength={320} value={tags} onChange={(e) => setTags(e.target.value)} />
			</label>
			<label>
				{t('Канал для локального каталога', 'Channel for the local directory')}
				<select disabled={!channels || busy} value={previewId.toString()} onChange={(e) => setPreviewId(BigInt(e.target.value))}>
					<option value="0">{t('Без предпросмотра', 'No preview')}</option>
					{previewId !== 0n && !preview && (
						<option disabled value={previewId.toString()}>{t('Выберите канал заново', 'Select a channel again')}</option>
					)}
					{channels?.map((ch) => (
						<option key={ch.channelId.toString()} value={ch.channelId.toString()}>{channelLabel(ch)}</option>
					))}
				</select>
				<small>{t('После одобрения показываем только название и тип. Визит и чтение сообщений остаются закрыты.', 'Approval shows only the name and type. It does not grant visits or message access.')}</small>
			</label>
			<label className={styles.share}>
				<input type="checkbox" checked={shareWithPartners} onChange={(e) => setShare(e.target.checked)} />
				{t(
					'Разрешить показ карточки всем текущим и будущим прямым партнёрам инстанса',
					'Share this listing with all current and future direct partners of this instance',
				)}
			</label>
			<p>
				{t(
					'Партнёры получат название, ID, описание, категорию, язык, теги и предупреждения. Они могут сохранить копию.',
					'Partners will receive the name, ID, description, category, language, tags and warnings. They can retain a copy.',
				)}
			</p>
			{error && <p role="alert">{error}</p>}
			<div className={styles.actions}>
				<Button small type="submit" disabled={paused || busy || !channels || (previewId !== 0n && !preview)}>
					{t('Отправить на проверку', 'Submit for review')}
				</Button>
				<Button small type="button" variant="secondary" disabled={busy} onClick={close}>
					{t('Отмена', 'Cancel')}
				</Button>
			</div>
		</form>
	);
}

function Listing({
	paused,
	card,
	view,
	admin,
	busy,
	run,
}: {
	paused: boolean;
	card: DirectoryCard;
	view: View;
	admin: boolean;
	busy: boolean;
	run: Run;
}) {
	const [action, setAction] = useState<'join' | 'edit' | 'withdraw' | 'remove'>();
	const {guildId, version, name, details, status, nsfw, contentWarning, warningText} = card;
	const ref = {guildId, version};
	const warning = nsfw || contentWarning;
	const review = (decision: Status) =>
		run(
			() =>
				homeApi().home.reviewDirectory({
					...ref,
					decision,
					approvePreview: decision === Status.APPROVED && !!card.preview,
					approveSharing: decision === Status.APPROVED && details?.shareWithPartners,
				}),
			guildId,
		);
	const join = () =>
		run(() => homeApi().home.joinDirectory({...ref, acceptNsfw: nsfw, acceptContentWarning: contentWarning}), guildId);
	const labels = {
		[Status.UNSPECIFIED]: t('Нет заявки', 'Not submitted'),
		[Status.PENDING]: t('На проверке', 'Pending review'),
		[Status.APPROVED]: t('Опубликовано', 'Published'),
		[Status.REJECTED]: t('Отклонено', 'Rejected'),
		[Status.REMOVED]: t('Снято администратором', 'Removed by administrator'),
	};
	async function confirm() {
		if (action === 'join') await join();
		if (action === 'withdraw') await run(() => homeApi().home.withdrawDirectory(ref));
		if (action === 'remove') await review(Status.REMOVED);
		setAction(undefined);
	}
	return (
		<article className={styles.card}>
			<div className={styles.heading}>
				<h3 dir="auto">{name}</h3>
				{view === View.OWNED && <span>{labels[status]}</span>}
			</div>
			{view !== View.PUBLIC && <small>ID {guildId.toString()}</small>}
			{view === View.PARTNERS && <strong dir="ltr">{card.partnerOrigin}</strong>}
			{(view === View.OWNED || view === View.PENDING) && details && (
				<strong>
					{details.shareWithPartners
						? t('Локальный каталог и союз инстансов', 'Local and partner directories')
						: t('Только локальный каталог', 'Local directory only')}
				</strong>
			)}
			{card.preview && <p dir="auto">{t('Канал', 'Channel')} · {channelLabel(card.preview)}</p>}
			{card.previewUnavailable && (
				<p className={styles.warning}>
					{t('Канал изменён или недоступен. Владельцу нужно обновить заявку.', 'The channel changed or is unavailable. The owner must update the application.')}
				</p>
			)}
			{warning && (
				<div className={styles.warning}>
					{nsfw && <strong>{t('18+ · Только для взрослых', '18+ · Adults only')}</strong>}
					{contentWarning && (
						<p>
							{t('Предупреждение о содержимом', 'Content warning')} {warningText}
						</p>
					)}
				</div>
			)}
			{action === 'edit' ? (
				<Application card={card} paused={paused} busy={busy} run={run} close={() => setAction(undefined)} />
			) : (
				<>
					{details && (
						<>
							<div className={styles.tags}>
								<strong>{categories(t).get(details.category)}</strong>
								<span>{details.language.toUpperCase()}</span>
							</div>
							<p dir="auto">{details.description}</p>
							{!!details.tags.length && (
								<div className={styles.tags}>
									{details.tags.map((tag) => (
										<span key={tag}>#{tag}</span>
									))}
								</div>
							)}
						</>
					)}
					{action ? (
						<>
							<p>
								{action === 'join'
									? t(
											'Я ознакомился с предупреждением и подтверждаю, что могу просматривать это содержимое.',
											'I have read the warning and confirm I can view this content.',
										)
									: t(
											'Убрать карточку из каталога и закрыть вступление через него?',
											'Remove the listing and stop joins through the directory?',
										)}
							</p>
							<div className={styles.actions}>
								<Button small disabled={busy} onClick={confirm}>
									{action === 'join' ? t('Подтвердить и вступить', 'Confirm and join') : t('Подтвердить', 'Confirm')}
								</Button>
								<Button small variant="secondary" disabled={busy} onClick={() => setAction(undefined)}>
									{t('Отмена', 'Cancel')}
								</Button>
							</div>
						</>
					) : (
						<div className={styles.actions}>
							{view === View.PARTNERS && <PartnerLink origin={card.partnerOrigin} id={guildId} />}
							{view === View.PUBLIC && (
								<>
									{card.member ? (
										<Button small variant="secondary" onClick={() => selectGuild(guildId.toString())}>
											{t('Открыть', 'Open')}
										</Button>
									) : (
										<Button
											small
											disabled={busy || !card.joinable}
											onClick={() => (warning ? setAction('join') : void join())}
										>
											{card.joinable ? t('Вступить', 'Join') : t('Вход недоступен', 'Unavailable')}
										</Button>
									)}
									{admin && (
										<Button small variant="secondary" disabled={busy} onClick={() => setAction('remove')}>
											{t('Снять публикацию', 'Unlist')}
										</Button>
									)}
								</>
							)}
							{view === View.OWNED && (
								<>
									<Button small disabled={busy || paused} onClick={() => setAction('edit')}>
										{details ? t('Изменить заявку', 'Edit application') : t('Подать заявку', 'Apply')}
									</Button>
									{details && (
										<Button small disabled={busy} variant="secondary" onClick={() => setAction('withdraw')}>
											{t('Отозвать', 'Withdraw')}
										</Button>
									)}
								</>
							)}
							{view === View.PENDING && (
								<>
									<Button small disabled={busy || card.previewUnavailable} onClick={() => review(Status.APPROVED)}>
										{details?.shareWithPartners
											? t('Одобрить для инстанса и союза', 'Approve locally and for partners')
											: t('Одобрить', 'Approve')}
									</Button>
									<Button small variant="secondary" disabled={busy} onClick={() => review(Status.REJECTED)}>
										{t('Отклонить', 'Reject')}
									</Button>
								</>
							)}
						</div>
					)}
				</>
			)}
		</article>
	);
}

function PartnerLink({origin, id}: {origin: string; id: bigint}) {
	const [confirm, setConfirm] = useState(false);
	let url: URL;
	try {
		url = new URL(origin);
	} catch {
		return null;
	}
	if (url.protocol !== 'https:' || url.username || url.password || url.pathname !== '/' || url.search || url.hash)
		return null;
	if (!confirm)
		return (
			<Button small onClick={() => setConfirm(true)}>
				{t('Перейти на инстанс', 'Visit instance')}
			</Button>
		);
	return (
		<>
			<p>
				{t(
					'Вы откроете другой инстанс в новой вкладке. Он увидит ваш IP-адрес. Понадобится местный аккаунт.',
					'The other instance will open in a new tab and see your IP address. A local account there is required.',
				)}
			</p>
			<a
				className={styles.external}
				href={url.origin + '/directory/#' + id.toString()}
				target="_blank"
				rel="noopener noreferrer"
				referrerPolicy="no-referrer"
			>
				{t('Открыть ', 'Open ')}
				{url.origin}
			</a>
			<Button small variant="secondary" onClick={() => setConfirm(false)}>
				{t('Отмена', 'Cancel')}
			</Button>
		</>
	);
}

export function Directory({admin}: {admin: boolean}) {
	const [view, setView] = useState(View.PUBLIC);
	const [query, setQuery] = useState('');
	const [category, setCategory] = useState('');
	const [language, setLanguage] = useState('');
	const [pages, setPages] = useState([0n]);
	const [paused, setPaused] = useState(false);
	const [cards, setCards] = useState<DirectoryCard[]>([]);
	const [next, setNext] = useState(0n);
	const [revision, setRevision] = useState(0);
	const [loading, setLoading] = useState(true);
	const [saving, setSaving] = useState(false);
	const [error, setError] = useState('');
	const busy = loading || saving;
	const beforeId = pages[pages.length - 1];
	function reset() {
		setPages([0n]);
		setQuery('');
		setCategory('');
		setLanguage('');
		setRevision((v) => v + 1);
	}
	useEffect(() => {
		let active = true;
		setError('');
		setLoading(true);
		setCards([]);
		setNext(0n);
		if (language && !new RegExp('^' + languagePattern + '$').test(language)) {
			setLoading(false);
			setError(t('Введите код языка, например ru или en-US.', 'Enter a language code such as en or en-US.'));
			return;
		}
		const timer = setTimeout(
			async () => {
				try {
					const result = await homeApi().home.listDirectory({view, query, category, language, beforeId});
					if (active) {
						setPaused(result.applicationsPaused);
						setCards(result.cards);
						setNext(result.nextBeforeId);
					}
				} catch {
					if (active)
						setError(
							t('Не удалось загрузить каталог. Повторите попытку.', 'Unable to load directory. Please try again.'),
						);
				} finally {
					if (active) setLoading(false);
				}
			},
			query || language ? 300 : 0,
		);
		return () => {
			active = false;
			clearTimeout(timer);
		};
	}, [view, query, category, language, beforeId, revision]);
	const run: Run = async (job, listingId) => {
		if (busy) return false;
		setSaving(true);
		setError('');
		try {
			await job();
			setRevision((v) => v + 1);
			return true;
		} catch (cause) {
			if (kitsulanError(cause)?.reason === ErrorReason.DIRECTORY_APPLICATIONS_PAUSED) {
				setPaused(true);
				return false;
			}
			if (
				listingId !== undefined &&
				cause instanceof ConnectError &&
				(cause.code === Code.NotFound || cause.code === Code.Aborted)
			) {
				setCards((current) => current.filter((card) => card.guildId !== listingId));
				setError(
					t(
						'Карточка изменилась или снята с публикации. Обновите список.',
						'The listing changed or was removed. Refresh the list.',
					),
				);
				return false;
			}
			setError(
				t(
					'Действие не выполнено. Проверьте данные и обновите список.',
					'Action failed. Check the details and refresh the list.',
				),
			);
			return false;
		} finally {
			setSaving(false);
		}
	};
	const tabs = [View.PUBLIC, View.PARTNERS, View.OWNED, ...(admin ? [View.PENDING] : [])];
	return (
		<section className={styles.directory}>
			<div className={styles.actions}>
				{tabs.map((v) => (
					<Button
						small
						key={v}
						disabled={saving}
						variant={view === v ? 'primary' : 'secondary'}
						onClick={() => {
							setView(v);
							reset();
						}}
					>
						{v === View.PUBLIC
							? t('Каталог', 'Explore')
							: v === View.PARTNERS
								? t('Союз инстансов', 'Partners')
								: v === View.OWNED
									? t('Мои заявки', 'My listings')
									: t('На проверке', 'Review queue')}
					</Button>
				))}
				<Button small variant="secondary" disabled={busy} onClick={() => setRevision((v) => v + 1)}>
					{t('Обновить', 'Refresh')}
				</Button>
			</div>
			{paused && (view === View.OWNED || view === View.PENDING) && (
				<p role="status">{t('Приём и изменение заявок приостановлены. Поданные заявки можно отозвать или рассмотреть.', 'New applications and edits are paused. Existing applications can still be withdrawn or reviewed.')}</p>
			)}
			{admin && view === View.PARTNERS && (
				<details>
					<summary>{t('Управление партнёрами', 'Manage partners')}</summary>
					<DirectoryPeers />
				</details>
			)}
			{(view === View.PUBLIC || view === View.PARTNERS) && (
				<div className={styles.filters}>
					<input
						type="search"
						disabled={saving}
						aria-label={t('Поиск', 'Search')}
						placeholder={t('Название, описание или тег', 'Name, description or tag')}
						maxLength={100}
						value={query}
						onChange={(e) => {
							setQuery(e.target.value);
							setPages([0n]);
						}}
					/>
					<Category
						disabled={saving}
						all
						value={category}
						onChange={(v) => {
							setCategory(v);
							setPages([0n]);
						}}
					/>
					<input
						disabled={saving}
						placeholder={t('Язык (ru)', 'Language (en)')}
						aria-label={t('Код языка', 'Language code')}
						maxLength={6}
						value={language}
						onChange={(e) => {
							setLanguage(e.target.value);
							setPages([0n]);
						}}
					/>
				</div>
			)}
			{error && <p role="alert">{error}</p>}
			{loading && <p>{t('Загрузка…', 'Loading…')}</p>}
			{!loading && !error && !cards.length && (
				<p>
					{view === View.PUBLIC || view === View.PARTNERS
						? t('Сообщества не найдены.', 'No communities found.')
						: view === View.OWNED
							? t('Здесь появятся сообщества, которыми вы владеете.', 'Communities you own will appear here.')
							: t('Нет заявок на проверку.', 'No pending applications.')}
				</p>
			)}
			<div className={styles.grid}>
				{cards.map((card) => (
					<Listing
						key={card.partnerOrigin + '#' + card.guildId.toString()}
						card={card}
						paused={paused}
						admin={admin}
						view={view}
						busy={busy}
						run={run}
					/>
				))}
			</div>
			<div className={styles.actions}>
				{pages.length > 1 && (
					<Button small variant="secondary" disabled={busy} onClick={() => setPages((p) => p.slice(0, -1))}>
						{t('Назад', 'Previous')}
					</Button>
				)}
				{next > 0n && (
					<Button small disabled={busy} onClick={() => setPages((p) => [...p, next])}>
						{t('Далее', 'Next')}
					</Button>
				)}
			</div>
		</section>
	);
}
