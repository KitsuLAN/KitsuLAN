defmodule Kitsulan.Guilds.Images do
  @moduledoc """
  Картинки сообщества — значок (Р282), баннер, заставка приглашения и фон карточки приглашения в
  чате (Р289): BLAKE3 в `kitsulan:instance` Kitsunebi, видит любой человек инстанса. Путь у всех
  один:

  1. Ссылка на присланную картинку — до процесса сообщества (`ref/1`): запрос в Kitsunebi не
     задерживает его команды. Ядро проверяет, что это картинка не больше предела, и берёт её
     размеры (у значка они не нужны).
  2. Команда сообщества пишет поля (`changes/1`) и в той же транзакции отпускает заменённые и
     убранные картинки, а также лишнюю ссылку на ту, что уже стояла (`released/2`).
  3. Команда не прошла — вызывающий снимает поставленные ссылки (`release/1`).

  Стёртое уборкой сообщество отпускает все свои картинки (`fields/0` — что выбрать).
  """

  alias Kitsulan.{Error, Files, Instance, Repo}
  alias Kitsulan.Guilds.Guild

  @fields [:icon_blake3, :banner_blake3, :splash_blake3, :embed_splash_blake3]

  # Поле картинки → поля её размеров.
  @sizes %{
    banner_blake3: {:banner_width, :banner_height},
    splash_blake3: {:splash_width, :splash_height},
    embed_splash_blake3: {:embed_splash_width, :embed_splash_height}
  }

  @size_fields @sizes |> Map.values() |> Enum.flat_map(&Tuple.to_list/1)

  @doc "Поля картинок в атрибутах команды и их размеров — их пишет `changes/1`, а не прочие правила."
  @spec keys() :: [atom()]
  def keys, do: @fields ++ @size_fields

  @doc """
  Ссылки на присланные картинки: `{:ok, поставленные, атрибуты с размерами}`. Не картинка, больше
  предела, нет файла — ошибка у своего поля, уже поставленные ссылки сняты.
  """
  @spec ref(map()) :: {:ok, [binary()], map()} | {:error, Error.t()}
  def ref(attrs) do
    max = Instance.limits().max_profile_image_bytes

    Enum.reduce_while(@fields, {:ok, [], attrs}, fn field, {:ok, refs, attrs} ->
      case Map.get(attrs, field) do
        value when value in [nil, ""] ->
          {:cont, {:ok, refs, attrs}}

        <<_::binary-size(32)>> = hash ->
          case Files.profile_image(hash, max, Atom.to_string(field)) do
            {:ok, size} -> {:cont, {:ok, [hash | refs], put_size(attrs, field, size)}}
            {:error, error} -> {:halt, {:error, error, refs}}
          end

        _other ->
          {:halt, {:error, Error.invalid(Atom.to_string(field), "32 байта BLAKE3"), refs}}
      end
    end)
    |> case do
      {:ok, refs, attrs} ->
        {:ok, refs, attrs}

      {:error, error, refs} ->
        release(refs)
        {:error, error}
    end
  end

  @doc "Снять ссылки, поставленные `ref/1`, — команда не прошла."
  @spec release([binary()]) :: :ok
  def release([]), do: :ok

  def release(hashes) do
    {:ok, :ok} = Repo.transaction(fn -> Files.release_profile_images!(hashes) end)
    :ok
  end

  @doc "Изменения строки сообщества: картинка с размерами; пусто — убрать вместе с размерами."
  @spec changes(map()) :: keyword()
  def changes(attrs) do
    Enum.flat_map(@fields, fn field ->
      case Map.get(attrs, field) do
        nil -> []
        "" -> [{field, nil} | sizes(field, nil, nil)]
        hash -> [{field, hash} | sizes(field, attrs)]
      end
    end)
  end

  @doc """
  Что отпустить после записи `attrs` поверх `guild`: заменённые и убранные картинки и лишнюю ссылку
  на ту, что уже стояла (её `ref/1` поставил ещё раз).
  """
  @spec released(Guild.t(), map()) :: [binary()]
  def released(guild, attrs) do
    for field <- @fields,
        new = Map.get(attrs, field),
        is_binary(new),
        old = Map.get(guild, field),
        hash = if(new == old, do: new, else: old),
        hash != nil,
        do: hash
  end

  @doc "Поля картинок для выборки уборкой — в порядке `@fields`."
  @spec fields() :: [atom()]
  def fields, do: @fields

  defp put_size(attrs, field, size) do
    case @sizes[field] do
      {width, height} -> attrs |> Map.put(width, size.width) |> Map.put(height, size.height)
      nil -> attrs
    end
  end

  defp sizes(field, attrs) do
    case @sizes[field] do
      {width, height} -> sizes(field, Map.get(attrs, width), Map.get(attrs, height))
      nil -> []
    end
  end

  defp sizes(field, width_value, height_value) do
    case @sizes[field] do
      {width, height} -> [{width, width_value}, {height, height_value}]
      nil -> []
    end
  end
end
