defmodule Kitsulan.Guilds.Images do
  @moduledoc """
  Картинки сообщества — значок (Р282), баннер, заставка приглашения и фон карточки приглашения в
  чате (Р289). Путь у них общий с визиткой инстанса — `Kitsulan.Files.ImageFields`: ссылка до
  процесса сообщества (`ref/1`), запись и отпуск заменённых в транзакции структуры (`changes/1`,
  `released/2`), снятие ссылок, если команда не прошла (`release/1`). Стёртое уборкой сообщество
  отпускает все свои картинки (`fields/0` — что выбрать).
  """

  alias Kitsulan.Files.ImageFields
  alias Kitsulan.Guilds.Guild

  # Поле картинки → поля её размеров; у значка они не нужны.
  @fields [
    icon_blake3: nil,
    banner_blake3: {:banner_width, :banner_height},
    splash_blake3: {:splash_width, :splash_height},
    embed_splash_blake3: {:embed_splash_width, :embed_splash_height}
  ]

  @doc "Поля картинок в атрибутах команды и их размеров — их пишет `changes/1`, а не прочие правила."
  @spec keys() :: [atom()]
  def keys, do: ImageFields.keys(@fields)

  @spec ref(map()) :: {:ok, [binary()], map()} | {:error, Kitsulan.Error.t()}
  def ref(attrs), do: ImageFields.ref(@fields, attrs)

  @spec release([binary()]) :: :ok
  def release(hashes), do: ImageFields.release(hashes)

  @spec changes(map()) :: keyword()
  def changes(attrs), do: ImageFields.changes(@fields, attrs)

  @spec released(Guild.t(), map()) :: [binary()]
  def released(guild, attrs), do: ImageFields.released(@fields, guild, attrs)

  @doc "Поля картинок для выборки уборкой."
  @spec fields() :: [atom()]
  def fields, do: Keyword.keys(@fields)
end
