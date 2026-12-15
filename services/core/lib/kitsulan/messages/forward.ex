defmodule Kitsulan.Messages.Forward do
  @moduledoc """
  Пересылка (Р351): сообщение-пересылка несёт снимок пересланного — текст, упоминания, стикеры, превью
  ссылок, время. Снимок не меняется вместе с исходным, упоминания в нём не уведомляют (у самой пересылки
  текста нет). Файлы снимка — копии в неймспейсе канала пересылки (`Kitsulan.Files`, `cas:copy`): это
  вложения самой пересылки — со своими ссылками, сроком и квотами, как у отправленных; картинки превью —
  тоже копии, в снимке.

  - **Что.** Обычное сообщение или пересылка; пересылка пересылки несёт снимок самого первого сообщения,
    а ссылка — на пересланную пересылку (её человек и видел). С выбором вложений и превью — пересылка
    медиа: без текста, упоминаний, стикеров и отметки правки.
  - **Права.** Исходное — в канале, который человек читает (`view_channel` и `read_history`); в канале
    пересылки — писать и, с файлами, прикладывать (проверяет писатель канала, как у отправки). Из канала
    18+ — в канал 18+ или в ЛС с отметкой чувствительного содержимого (Р389).
  """

  alias Kitsulan.{Error, Files, Messages, Repo}
  alias Kitsulan.Guilds.Mature
  alias Kitsulan.Messages.{Message, Store}

  @typedoc "Что переслать: сообщение и, для пересылки медиа, номера вложений и адреса превью."
  @type ref :: %{
          channel_id: non_neg_integer(),
          message_id: non_neg_integer(),
          attachment_indices: [non_neg_integer()],
          embed_urls: [String.t()]
        }

  @doc """
  Снимок пересылки `ref` от `user_id` в канал `channel_id` сообщества `guild_id` (0 — личный): снимок
  (картинки превью — ещё исходные, `copy_images/2`) и файлы для `Kitsulan.Files.attach/4` — с
  неймспейсом, откуда их копировать.
  """
  @spec prepare(non_neg_integer(), ref(), non_neg_integer(), non_neg_integer()) ::
          {:ok, %{forward: map(), files: [Files.ref()]}} | {:error, Error.t()}
  def prepare(user_id, ref, guild_id, channel_id) do
    with {:ok, source_guild} <- Messages.route(ref.channel_id),
         :ok <-
           Messages.authorize(source_guild, user_id, ref.channel_id, [
             :view_channel,
             :read_history
           ]),
         {:ok, source} <- Store.fetch(ref.channel_id, ref.message_id),
         :ok <- forwardable(source),
         {:ok, forward, files} <- choose(snapshot(source, source_guild), source.attachments, ref),
         {:ok, forward, files} <- protect(forward, files, guild_id, channel_id) do
      {:ok, %{forward: forward, files: Enum.map(files, &file_ref/1)}}
    end
  end

  @doc """
  Картинки превью снимка — в неймспейс `namespace` (копией или ссылкой, `Kitsulan.Files.copy_image/2`).
  Ответ — снимок с ними и сами картинки: отправка не удалась — их ссылки снимает вызывающий. Не вышло
  с одной — ссылки на уже поставленные снимаются, ошибка.
  """
  @spec copy_images(map(), String.t()) :: {:ok, map(), [map()]} | {:error, Error.t()}
  def copy_images(forward, namespace) do
    forward["embeds"]
    |> Enum.reduce_while({:ok, [], []}, fn embed, {:ok, embeds, images} ->
      case embed["image"] do
        %{} = image ->
          case Files.copy_image(namespace, image) do
            {:ok, copy} -> {:cont, {:ok, [%{embed | "image" => copy} | embeds], [copy | images]}}
            {:error, error} -> {:halt, {:error, error, images}}
          end

        nil ->
          {:cont, {:ok, [embed | embeds], images}}
      end
    end)
    |> case do
      {:ok, embeds, images} ->
        {:ok, %{forward | "embeds" => Enum.reverse(embeds)}, images}

      {:error, error, images} ->
        if images != [], do: Repo.transaction(fn -> Files.release!(images) end)
        {:error, error}
    end
  end

  # Звонок и версия релиза — не сообщения людей: их не пересылают.
  defp forwardable(%Message{kind: :default}), do: :ok

  defp forwardable(_message),
    do: {:error, Error.invalid("forward.message_id", "переслать можно только обычное сообщение")}

  # Источник 18+ сохраняется и при повторной пересылке через личный канал.
  # Состав выбранных медиа уже известен. Отметку ставит ядро до копирования файлов.
  defp protect(forward, files, guild_id, channel_id) do
    adult =
      forward["adult_source"] == true or
        (forward["guild_id"] != 0 and Mature.adult_channel?(forward["channel_id"]))

    cond do
      adult and guild_id != 0 and not Mature.adult_channel?(channel_id) ->
        {:error,
         Error.new(:permission_denied, "из канала 18+ нельзя пересылать в обычное сообщество")}

      adult ->
        embeds =
          Enum.map(forward["embeds"], fn
            %{"image" => %{} = image} = embed ->
              %{embed | "image" => Map.put(image, "sensitive", true)}

            embed ->
              embed
          end)

        snapshot = Map.merge(forward, %{"adult_source" => true, "embeds" => embeds})
        {:ok, snapshot, Enum.map(files, &Map.put(&1, "sensitive", true))}

      true ->
        {:ok, forward, files}
    end
  end

  # Что переслали — это сообщение; снимок — его или, у пересылки, самого первого.
  defp snapshot(%Message{forward: %{} = origin} = source, source_guild),
    do: Map.merge(origin, reference(source, source_guild))

  defp snapshot(%Message{} = source, source_guild) do
    Map.merge(reference(source, source_guild), %{
      "created_at" => Kitsulan.Time.to_ms(source.inserted_at),
      "edited_at" => Kitsulan.Time.to_ms(source.edited_at),
      "content" => source.content,
      "mention_user_ids" => source.mention_user_ids,
      "mention_role_ids" => source.mention_role_ids,
      "stickers" => source.stickers,
      "embeds" => if(source.embeds_suppressed, do: [], else: source.embeds)
    })
  end

  defp reference(source, source_guild),
    do: %{
      "guild_id" => source_guild,
      "channel_id" => source.channel_id,
      "message_id" => source.id
    }

  defp choose(forward, files, %{attachment_indices: [], embed_urls: []}),
    do: {:ok, forward, files}

  # Пересылка медиа: только выбранное, без текста.
  defp choose(forward, files, ref) do
    with {:ok, files} <- pick_files(files, ref.attachment_indices),
         {:ok, embeds} <- pick_embeds(forward["embeds"], ref.embed_urls) do
      {:ok,
       Map.merge(forward, %{
         "content" => "",
         "edited_at" => 0,
         "mention_user_ids" => [],
         "mention_role_ids" => [],
         "stickers" => [],
         "embeds" => embeds
       }), files}
    end
  end

  defp pick_files(files, indices) do
    indices = indices |> Enum.uniq() |> Enum.sort()

    if Enum.all?(indices, &(&1 < length(files))),
      do: {:ok, Enum.map(indices, &Enum.at(files, &1))},
      else: {:error, Error.invalid("forward.attachment_indices", "такого вложения нет")}
  end

  defp pick_embeds(embeds, urls) do
    wanted = MapSet.new(urls)
    picked = Enum.filter(embeds, &MapSet.member?(wanted, &1["url"]))

    if length(picked) == MapSet.size(wanted),
      do: {:ok, picked},
      else: {:error, Error.invalid("forward.embed_urls", "такого превью нет")}
  end

  # Файл исходного — с его неймспейсом: `Files.attach/4` скопирует его в неймспейс пересылки.
  defp file_ref(file) do
    %{
      blake3: Base.decode16!(file["blake3"], case: :lower),
      name: file["name"] || "file",
      spoiler: file["spoiler"] == true,
      sensitive: file["sensitive"] == true,
      description: file["description"] || "",
      from: file["ns"]
    }
  end
end
