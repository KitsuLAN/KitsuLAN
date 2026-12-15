defmodule Kitsulan.Guilds.Channel do
  @moduledoc "Канал гильдии. Переопределения прав — `overwrites` (без своих — от категории, Р34)."
  use Kitsulan.Schema

  @type t :: %__MODULE__{}

  # Поток канала — `Kitsulan.Messages.Stream` с тем же id (Р84). Числа 1–8 —
  # значения guild.v1.ChannelKind; «Релизы» (Р307) — сообщения-версии релизов, «Новости» (Р359) —
  # текстовый канал, сообщения которого публикуют подписчикам (`Kitsulan.News`).
  schema "guild_channels" do
    field :guild_id, :id
    field :parent_id, :id

    field :kind, Ecto.Enum,
      values: [
        text: 1,
        voice: 2,
        category: 3,
        releases: 4,
        news: 5,
        forum: 6,
        media: 7,
        link: 8,
        stage: 9,
        broadcast: 10
      ]

    field :name, :string
    field :url, :string
    field :topic, :string, default: ""
    field :position, :integer, default: 0

    # Публичный архив (Р40, Р47): открыт с public_since; nil — вся история.
    field :public_archive, :boolean, default: false
    field :public_since, :utc_datetime_usec
    field :nsfw, :boolean, default: false

    # Своё предупреждение о содержимом (паритет 2.3, Р364, `Kitsulan.Guilds.Mature`); нет — как у сообщества.
    field :content_warning, :boolean, default: false
    field :content_warning_text, :string, default: ""
    # Медленный режим (Р44); 0 — выключен.
    field :slowmode_ms, :integer, default: 0

    # Голосовой канал (Ш7, Р261): предел участников (0 — без предела) и битрейт, бит/с (0 — по
    # умолчанию инстанса).
    field :user_limit, :integer, default: 0
    field :bitrate, :integer, default: 0

    # Голосовой канал (Р369): сколько подключений одного человека может быть в канале сразу.
    field :voice_connection_limit, :integer, default: 5

    # Сквозное шифрование звонка (Ш7д, Р326): вход — только с блоком журнала звонка.
    field :e2ee, :boolean, default: false

    # Узел звонков (Р341, `Kitsulan.Voice.Nodes`); 0 — «Автоматически», удалённый узел — тоже.
    field :voice_node_id, :integer, default: 0

    # Текстовый и новостной (Р360): умолчания новых веток — срок автоархива (минуты; 0 — 3 дня) и
    # медленный режим.
    field :default_auto_archive_minutes, :integer, default: 0
    embeds_one :forum, Kitsulan.Guilds.Forum, on_replace: :delete
    field :default_thread_slowmode_ms, :integer, default: 0

    # Мягкое удаление (REVIEW_db.md § 7.3): канала уже нет, сообщения стирает уборка.
    field :deleted_at, :utc_datetime_usec
    field :overwrites, {:array, :any}, virtual: true, default: []
    timestamps()
  end

  @doc """
  Есть ли у канала вида `kind` сообщения: текстовый, новостной (Р359), чат голосового (Р353) и «Релизы»
  (Р307).
  """
  @spec messages?(atom()) :: boolean()
  def messages?(kind), do: kind in [:text, :news, :voice, :stage, :broadcast, :releases]

  @doc """
  Пишут ли люди в канал вида `kind`: текстовый, новостной (Р359) и чат голосового (Р353); в «Релизы» —
  версии релиза.
  """
  @spec chat?(atom()) :: boolean()
  def chat?(kind), do: kind in [:text, :news, :voice, :stage, :broadcast]

  @doc "Адрес канала-ссылки. Ядро хранит адрес, запросы к сайту не выполняет."
  def link_url(kind, value, field \\ "url")

  def link_url(:link, value, field) when is_binary(value) do
    url = String.trim(value)

    with true <- byte_size(url) <= 8192 and length(String.to_charlist(url)) in 1..2048,
         false <- Regex.match?(~r/[\s\p{Cc}\p{Cf}\\]/u, url),
         [_, authority] <- Regex.run(~r{\Ahttps?://([^/?#]+)}, url),
         false <- String.ends_with?(authority, ":"),
         {:ok, %URI{userinfo: nil, host: host, port: port}} when port in 1..65535 <-
           URI.new(URI.encode(url)),
         true <- valid_host?(host) do
      {:ok, url}
    else
      _ ->
        {:error,
         Kitsulan.Error.invalid(
           field,
           "нужен адрес HTTP или HTTPS без логина и пароля, до 2048 символов"
         )}
    end
  end

  def link_url(:link, _, field), do: {:error, Kitsulan.Error.invalid(field, "нужен адрес ссылки")}
  def link_url(_, url, _) when url in [nil, ""], do: {:ok, nil}

  def link_url(_, _, field),
    do: {:error, Kitsulan.Error.invalid(field, "адрес только у канала-ссылки")}

  defp valid_host?(host) when is_binary(host) and byte_size(host) in 1..253 do
    if String.contains?(host, ":") or Regex.match?(~r/^[0-9.]+$/, host) do
      match?({:ok, _}, :inet.parse_strict_address(String.to_charlist(host)))
    else
      host
      |> String.split(".")
      |> Enum.all?(&Regex.match?(~r/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i, &1))
    end
  end

  defp valid_host?(_), do: false

  # Умолчания веток (Р360): срок — 0 («3 дня») или срок Fluxer, медленный режим — до 6 часов.
  def thread_defaults_error(minutes, _ms) when minutes not in [0, 60, 1440, 4320, 10080],
    do: Kitsulan.Error.invalid("default_auto_archive_minutes", "0, 60, 1440, 4320 или 10080")

  def thread_defaults_error(_minutes, ms) when ms > 21_600_000,
    do: Kitsulan.Error.invalid("default_thread_slowmode_ms", "не больше 6 часов")

  def thread_defaults_error(_minutes, _ms), do: nil

  @doc "Подключений одного человека в голосовом канале по умолчанию — как у Fluxer (Р369)."
  @spec default_voice_connection_limit() :: pos_integer()
  def default_voice_connection_limit, do: 5

  @doc "Предел подключений одного человека в голосовом канале (Р369)."
  @spec max_voice_connection_limit() :: pos_integer()
  def max_voice_connection_limit, do: 100

  def max_users(kind) when kind in [:stage, :broadcast], do: 10_000
  def max_users(_kind), do: 99

  def max_bitrate(kind) when kind in [:stage, :broadcast],
    do: min(64_000, Kitsulan.Voice.max_bitrate())

  def max_bitrate(_kind), do: Kitsulan.Voice.max_bitrate()
end
