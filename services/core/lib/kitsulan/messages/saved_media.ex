defmodule Kitsulan.Messages.SavedMedia do
  @moduledoc "Личные копии вложений и изображений превью в Kitsunebi (Р397)."
  import Ecto.Query
  alias Kitsulan.{Error, Files, Instance, Messages, Repo, Snowflake}
  alias Kitsulan.Guilds.Mature
  alias Kitsulan.Messages.Store

  @fields [:id, :user_id, :name, :alt_text, :tags, :file, :adult]
  def namespace(uid), do: "kitsulan:saved:#{uid}"
  defp owned(uid), do: from(m in "saved_media", where: m.user_id == ^uid)
  defp item(uid, id), do: from(m in owned(uid), where: m.id == ^id)
  defp missing, do: Error.new(:not_found, "медиа не найдено")

  def list(uid),
    do: Repo.all(from m in owned(uid), order_by: [desc: m.id], select: map(m, @fields))

  defp change(uid, fun) do
    result =
      Repo.transaction(fn ->
        case Repo.query!(
               "SELECT id FROM users WHERE id=$1 AND deleted_at IS NULL FOR NO KEY UPDATE",
               [uid]
             ) do
          %{num_rows: 1} -> fun.()
          _ -> Repo.rollback(missing())
        end
      end)

    if match?({:ok, _}, result),
      do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{uid}", :saved_media_changed)

    result
  end

  defp label(name, alt, tags) do
    name = String.trim(name)
    tags = tags |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    cond do
      String.length(name) not in 1..100 or String.contains?(name, <<0>>) ->
        {:error, Error.invalid("name", "название — 1–100 символов")}

      String.length(alt) > Files.max_description() or String.contains?(alt, <<0>>) ->
        {:error, Error.invalid("alt_text", "недопустимое описание")}

      length(tags) > 20 or
          Enum.any?(tags, &(String.length(&1) > 64 or String.contains?(&1, <<0>>))) ->
        {:error, Error.invalid("tags", "до 20 тегов по 64 символа")}

      true ->
        {:ok, %{name: name, alt_text: String.trim(alt), tags: tags}}
    end
  end

  # Ни адрес, ни пространство имён, ни хеш со стороны клиента не дают права на файл.
  def save(user, r) do
    uid = user.id

    with {:ok, meta} <- label(r.name, r.alt_text, r.tags),
         {:ok, guild} <- Messages.route(r.channel_id),
         :ok <- Messages.History.authorize(guild, uid, r.channel_id, r.message_id),
         {:ok, message} <- Store.fetch(r.channel_id, r.message_id),
         %{"ns" => _, "blake3" => hex} = source <- source(message, r.source),
         true <- media?(source),
         {:ok, hash} <- Base.decode16(hex, case: :lower),
         true <- r.expected_blake3 == "" or r.expected_blake3 == hash,
         adult =
           (guild != 0 and Mature.adult_channel?(r.channel_id)) or
             (message.forward || %{})["adult_source"] == true,
         :ok <- readable(uid, guild, message, source),
         :ok <- available(uid, hash),
         {:ok, [file]} <-
           Files.attach(namespace(uid), [ref(source, meta.alt_text, adult)], 1, %{
             large: Instance.limits().large_attachment_bytes,
             decide: fn _ -> %{keep: :pin, healthy: 1, outside_quota: false} end
           }) do
      persist(user, meta, file, hash, adult)
    else
      {:error, _} = error -> error
      _ -> {:error, Error.invalid("source", "нужно доступное изображение, видео или аудио")}
    end
  end

  defp readable(uid, 0, message, %{"sensitive" => true}) do
    # Для пары сохраняем проверку обеих сторон даже для собственных сообщений.
    # В группе второй стороной служит автор видимого сообщения.
    participant =
      Repo.get_by(Kitsulan.Direct.Participant, channel_id: message.channel_id, user_id: uid)

    peer = if participant, do: participant.peer_id, else: message.author_id

    if is_integer(peer),
      do:
        Kitsulan.Direct.Commands.check_media(%{user_id: uid, peer_id: peer}, %{
          attachments: [%{"sensitive" => true}]
        }),
      else: {:error, missing()}
  end

  defp readable(_, _, _, _), do: :ok

  defp source(message, {:attachment_index, i}), do: Enum.at(message.attachments, i)

  defp source(message, {:embed_index, i}) do
    embeds = if message.forward, do: message.forward["embeds"], else: message.embeds
    unless message.embeds_suppressed, do: get_in(Enum.at(embeds || [], i), ["image"])
  end

  defp source(_, _), do: nil

  defp media?(%{"mime" => mime}) when is_binary(mime),
    do: String.starts_with?(mime, ["image/", "audio/", "video/"]) and mime != "image/svg+xml"

  defp media?(_), do: false

  defp available(uid, hash) do
    max_count = Instance.settings().max_saved_media

    cond do
      Repo.exists?(from m in owned(uid), where: m.blake3 == ^hash) ->
        {:error, Error.invalid("source", "файл уже сохранён")}

      Repo.aggregate(owned(uid), :count) >= max_count ->
        {:error,
         Error.new(:limit_exceeded, "предел сохранённых медиа",
           reason: :saved_media_limit,
           params: %{max: max_count}
         )}

      true ->
        :ok
    end
  end

  defp persist(user, meta, file, hash, adult) do
    uid = user.id

    result =
      change(uid, fn ->
        with :ok <- available(uid, hash),
             true <- media?(file),
             :ok <- Files.Holds.check(user, 0, [{file["ns"], hash, file["size"]}]) do
          row =
            Map.merge(meta, %{id: Snowflake.next_id(), user_id: uid, file: file, adult: adult})

          Repo.insert_all("saved_media", [Map.merge(row, %{blake3: hash, size: file["size"]})])
          row
        else
          false -> Repo.rollback(Error.invalid("source", "не медиа"))
          {:error, error} -> Repo.rollback(error)
        end
      end)

    if match?({:error, _}, result), do: Repo.transaction(fn -> Files.release!([file]) end)
    result
  end

  defp ref(file, alt, adult) do
    %{
      from: file["ns"],
      blake3: Base.decode16!(file["blake3"], case: :lower),
      name: file["name"] || "media",
      description: alt,
      spoiler: file["spoiler"] == true,
      media_check: file["media_check"],
      sensitive: adult or file["sensitive"] == true
    }
  end

  def for_send(_, 0, _, _), do: {:ok, []}

  def for_send(uid, id, guild, channel) do
    case Repo.one(from m in item(uid, id), select: map(m, @fields)) do
      nil ->
        {:error, missing()}

      row ->
        if row.adult and guild != 0 and not Mature.adult_channel?(channel) do
          {:error,
           Error.new(:permission_denied, "из канала 18+ нельзя отправлять в обычное сообщество")}
        else
          {:ok, [ref(row.file, row.alt_text, row.adult)]}
        end
    end
  end

  def edit(uid, r) do
    change(uid, fn ->
      row =
        Repo.one(from m in item(uid, r.id), select: map(m, @fields)) || Repo.rollback(missing())

      tags = if r.replace_tags, do: r.tags, else: row.tags

      case label(r.name || row.name, r.alt_text || row.alt_text, tags) do
        {:ok, changes} ->
          Repo.update_all(item(uid, r.id), set: Map.to_list(changes))
          Map.merge(row, changes)

        {:error, error} ->
          Repo.rollback(error)
      end
    end)
  end

  def delete(uid, id), do: change(uid, fn -> release!(item(uid, id)) end)
  def clear!(uid), do: release!(owned(uid))

  defp release!(query) do
    {_, files} = Repo.delete_all(from m in query, select: m.file)
    Files.release!(files)
  end
end
