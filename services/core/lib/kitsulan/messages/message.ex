defmodule Kitsulan.Messages.Message do
  @moduledoc """
  Сообщение канала. Ключ — (`channel_id`, `id`) (Р91); id — Snowflake, внутри
  канала строго растёт: его выдаёт голова потока (`Kitsulan.Messages.Store`).

  Источник — представление `message_views` (Р311): строка `messages` и её дочерние строки
  (упоминания, сводка реакций, вложения) одним запросом. Собранные поля (`writable: :never`) не
  пишутся — упоминания и вложения пишет `Store` строками, сводку реакций ведёт триггер базы.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  @timestamps_opts [type: :utc_datetime_usec]
  schema "message_views" do
    field :channel_id, :id, primary_key: true
    field :id, :id, primary_key: true
    field :author_id, :id
    field :content, :string
    field :edited_at, :utc_datetime_usec
    field :edit_issued_at, :utc_datetime_usec
    field :reply_to_id, :id
    field :mention_user_ids, {:array, :integer}, default: [], writable: :never
    field :mention_role_ids, {:array, :integer}, default: [], writable: :never
    field :mention_everyone, :boolean, default: false
    field :nonce, Kitsulan.UInt64, default: 0
    field :created_pts, :integer

    # Сводка реакций (Р75): эмодзи в порядке появления и сколько каждым.
    field :reaction_emojis, {:array, :string}, default: [], writable: :never
    field :reaction_counts, {:array, :integer}, default: [], writable: :never
    field :pinned_at, :utc_datetime_usec

    # Вложения (Ш6а): сведения о файлах в Kitsunebi (`Kitsulan.Files`) — строковые
    # ключи: "ns", "blake3" (hex), "name", "size", "mime", "width", "height",
    # "thumbnail" (hex), "thumbhash" (base64), "spoiler", "description"; у большого файла
    # (Ш6г) — "pinned", "node_until" (секунды Unix), "outside_quota". Строки
    # `message_attachments` (Р311), пишет `Store`.
    field :attachments, Kitsulan.JsonList, default: [], writable: :never

    # Стикеры (Р292): %{"id", "name", "animated"} — какими были при отправке.
    field :stickers, Kitsulan.JsonList, default: []

    # Превью ссылок (Ш6в, `Kitsulan.Messages.Embeds`): строковые ключи "url", "kind" ("link",
    # "article", "image"), "title", "description", "site_name", "color" (RGB или nil), "image" —
    # сведения о файле, как у вложения, или nil. Убраны (Р226) — пусто и `embeds_suppressed`.
    field :embeds, Kitsulan.JsonList, default: []
    field :embeds_suppressed, :boolean, default: false

    # Вид (Р284): обычное, звонок в личном канале или версия релиза (Р307); у звонка — кто побывал в
    # голосе и когда он кончился (nil — идёт).
    field :kind, Ecto.Enum,
      values: [
        default: 0,
        call: 1,
        release: 2,
        channel_follow: 3,
        thread_created: 4,
        thread_member_added: 5,
        thread_member_removed: 6,
        thread_renamed: 7,
        # Участник вошёл в сообщество (паритет 2.3, Р364): в системном канале, автор — вошедший.
        member_joined: 8
      ],
      default: :default

    field :call_participant_ids, {:array, :integer}, default: []
    field :call_ended_at, :utc_datetime_usec

    # Версия релиза (Р307, `Kitsulan.Releases`): строковые ключи "name", "version", "notes", "seq",
    # "manifest" (hex), "file_count", "size", "namespace", "superseded", "withdrawn".
    field :release, :map

    # Пересылка (Р351, `Kitsulan.Messages.Forward`): снимок пересланного — строковые ключи "guild_id",
    # "channel_id", "message_id" (что переслали), "created_at", "edited_at" (мс; 0 — не правлено),
    # "content", "mention_user_ids", "mention_role_ids", "stickers", "embeds" — как у сообщения; файлы
    # снимка — вложения самой пересылки. nil — не пересылка.
    field :notification_nsfw, :boolean, default: false
    field :forward, :map

    # Чужие торренты (Р357, `Kitsulan.Messages.Torrents`), которые сводит трекер сообщества: строковые
    # ключи "v1", "v2" (hex), "name", "size", "files", "attachment" (BLAKE3 `.torrent`-вложения, hex;
    # нет — magnet-ссылка текста). Строки `message_torrents`, пишет `Store`.
    field :torrents, Kitsulan.JsonList, default: [], writable: :never

    # Новостные каналы (Р359, `Kitsulan.News`): когда опубликовано подписчикам (nil — нет); у копии
    # публикации — источник: строковые ключи "follow_id", "guild_id", "channel_id", "message_id",
    # "guild_name", "channel_name", "guild_icon" (hex или nil), "source_deleted"; у сообщения «канал
    # подписан» (`:channel_follow`) — на что: "guild_id", "channel_id", "guild_name", "channel_name".
    # Пишут функции потока.
    field :published_at, :utc_datetime_usec, writable: :never
    field :webhook, :map, writable: :never
    field :crosspost, :map, writable: :never
    field :follow, :map, writable: :never

    # Ветки (Р360, `Kitsulan.Threads`): системное сообщение веток (`:thread_created`,
    # `:thread_member_added`, `:thread_member_removed`) — строковые ключи "thread_id", "name", "user_id";
    # пишет функция `add_thread_notice`. `thread` — ветка, созданная из этого сообщения (тот же id): сводка
    # из представления — "guild_id", "parent_id", "kind", "owner_id", "name", "archived", "locked",
    # "invitable", "auto_archive_minutes", "archived_at", "created_at" (мс), "slowmode_ms",
    # "message_count", "total_message_sent", "member_count", "last_message_id"; nil — ветки нет.
    field :thread_notice, :map, writable: :never
    field :thread, :map, writable: :never

    # Упоминание ролей в ветке добавило в неё не всех: людей больше 250 (`mark_thread_roles_capped`).
    field :thread_roles_capped, :boolean, default: false, writable: :never

    # Признаки для фильтров поиска (Р310, `Kitsulan.Messages.Search`). По вложениям — ставят функции
    # отправки и удаления вложения (вложения в своей таблице, Р311; убрать — Р352); остальные —
    # вычисляемые колонки базы из закрепа, стикеров, превью и текста. Ядро читает только «есть файл» — для превью ответа.
    field :has_file, :boolean, default: false, writable: :never

    for flag <- ~w(has_image has_video has_sound is_pinned has_sticker has_embed has_link)a do
      field flag, :boolean, writable: :never, load_in_query: false
    end

    # Кто чем отреагировал: user_id => [эмодзи] — только для тех, кому
    # сообщение уходит (`Kitsulan.Messages.Store.with_reactions/2` и
    # `with_reactors/1`); по нему `Reaction.me` глазами получателя.
    field :visit_inserted_at_ms, :integer, virtual: true, default: 0
    field :reacted, :map, virtual: true, default: %{}
    timestamps(updated_at: false)
  end

  @doc "Сообщение глазами одного получателя: чужие реакции не нужны."
  @spec for_viewer(t(), non_neg_integer()) :: t()
  def for_viewer(%__MODULE__{} = message, viewer_id),
    do: %{message | reacted: Map.take(message.reacted, [viewer_id])}
end
