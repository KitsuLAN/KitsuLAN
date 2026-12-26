defmodule Kitsulan.BotMedia do
  @moduledoc "Файлы Bot API. Клиенту возвращаем только метаданные собственных вложений."
  alias Kitsulan.{BotAPI, Error, Instance, Repo, Secret, WebhookMedia}
  alias Kitsulan.Guilds.MediaFilter
  alias Kitsulan.Messages.Store

  # ID привязан к сообщению и не меняется при удалении соседнего файла.
  defp id(mid, f) do
    <<n::63, _::bitstring>> = Secret.hash([<<mid::64>>, f["blake3"], f["name"]])
    to_string(max(n, 10))
  end

  def metadata(%{author_id: uid, attachments: files, id: mid}, uid) when is_integer(uid) do
    for f <- files do
      %{
        id: id(mid, f),
        filename: f["name"],
        url: "",
        proxy_url: "",
        description: f["description"],
        size: f["size"],
        content_type: f["mime"],
        width: f["width"],
        height: f["height"]
      }
    end
  end

  def metadata(_, _), do: []

  defp staged(entries) do
    for %{"id" => id, "filename" => name, "upload_filename" => <<key::binary-size(43)>>} = entry <-
          entries,
        id in ~w(0 1 2 3 4 5 6 7 8 9),
        is_binary(name),
        is_binary(Map.get(entry, "content_type", "")),
        Map.get(entry, "flags", 0) == 0 do
      {String.to_integer(id),
       %{
         name: name,
         ticket: Secret.hash(key),
         declared: Map.get(entry, "file_size", :unspecified)
       }}
    end
  end

  def parse(map, uploads, edit) do
    entries = Map.get(map, "attachments", [])

    with true <- is_list(entries) and length(entries) <= 10,
         true <- Enum.all?(entries, &is_map/1),
         entries =
           Enum.map(entries, fn
             e ->
               # discord.js AttachmentBuilder заполняет необязательные поля null.
               e =
                 Map.reject(e, fn {key, v} ->
                   key in ~w(title waveform duration duration_secs description) and is_nil(v)
                 end)

               if is_integer(e["id"]), do: Map.put(e, "id", to_string(e["id"])), else: e
           end),
         {old, new} =
           Enum.split_with(entries, fn e -> is_binary(e["id"]) and byte_size(e["id"]) > 1 end),
         true <- edit or old == [],
         true <-
           Enum.all?(old, fn e ->
             is_binary(e["id"]) and not Map.has_key?(e, "upload_filename")
           end),
         true <-
           Enum.all?(new, fn e ->
             allowed =
               if Map.has_key?(e, "upload_filename"),
                 do: ~w(id filename description upload_filename file_size content_type flags),
                 else: ~w(id filename description)

             Map.keys(e) -- allowed == []
           end),
         pending = Enum.filter(new, &Map.has_key?(&1, "upload_filename")),
         slots = staged(pending),
         true <- length(slots) == length(pending) and (slots == [] or uploads == []),
         {:ok, files} <- WebhookMedia.file_metadata(new, uploads ++ slots) do
      keep =
        if edit and not Map.has_key?(map, "attachments"),
          do: :all,
          else: Enum.map(old, & &1["id"])

      {:ok, %{files: files, cards: [], text: map["content"], keep: keep, checks: %{}}}
    else
      _ -> :invalid
    end
  end

  def submit(actor, cid, op, %{files: []}), do: BotAPI.channel(actor, cid, op)

  def submit(actor, cid, op, data) do
    mid = if elem(op, 0) == :edit, do: elem(op, 1)

    with {:ok, {gid, role}} <- BotAPI.channel(actor, cid, {:upload, mid}) do
      data =
        if match?([%{ticket: _} | _], data.files) do
          fingerprint =
            Secret.hash(
              :erlang.term_to_binary({actor, role, data.text, data.files}, [:deterministic])
            )

          Map.put(data, :staged_fingerprint, fingerprint)
        else
          data
        end

      case Kitsulan.BotUploads.resolve(data.files, actor, cid, role) do
        {:ok, files} ->
          prepare(actor, cid, op, %{data | files: files}, gid, mid)

        :invalid ->
          # После удаления временной записи допустим лишь повтор уже завершённого POST.
          case op do
            {:post, _, nonce, true} ->
              replay = {:post, Map.put(data, :replay_only, true), nonce, true}

              case BotAPI.channel(actor, cid, replay) do
                {:ok, {message, false}} -> {:ok, message}
                error -> error
              end

            _ ->
              :invalid
          end
      end
    end
  end

  defp prepare(actor, cid, op, data, gid, mid) do
    with {:ok, prepared} <- WebhookMedia.prepare(gid, cid, data, elem(actor, 0)) do
      files = data.files
      tickets = for %{ticket: key} <- files, do: key
      prepared = Map.put(prepared, :tickets, tickets)
      checks = MediaFilter.prepare(gid, cid, nil, prepared.files, [])
      next = put_elem(op, if(mid, do: 2, else: 1), %{prepared | checks: checks})

      case BotAPI.channel(actor, cid, next) do
        {:ok, {message, true}} ->
          {:ok, message}

        result ->
          WebhookMedia.release(prepared.files)

          case result do
            {:ok, {message, false}} -> {:ok, message}
            other -> other
          end
      end
    end
  end

  def fingerprint(%{staged_fingerprint: hash}), do: hash
  def fingerprint(%{files: [], text: text}), do: Secret.hash(text || "")

  def fingerprint(data),
    do: Secret.hash(:erlang.term_to_binary({data.text, data.sources}, [:deterministic]))

  def plan(state, cid, actor, data, message) do
    old = if message, do: message.attachments, else: []

    keep =
      for {f, i} <- Enum.with_index(old),
          data.keep == :all or id(message.id, f) in data.keep,
          do: i

    {files, []} = MediaFilter.apply_checks(state, cid, nil, data.files, [], data.checks)
    names = Enum.map(keep, &Enum.at(old, &1)["name"]) ++ Enum.map(files, & &1["name"])
    text = data.text || (message && message.content) || ""

    with true <- data.keep == :all or length(keep) == length(data.keep),
         true <-
           length(names) <= Instance.limits().max_attachments_per_message and
             Enum.uniq(names) == names,
         {:ok, content} <- Store.check_content(text, actor, names != []) do
      {:ok, content, {state.guild.id, keep, files, length(keep) != length(old) or files != []}}
    else
      false -> {:error, Error.invalid("attachments", "Проверьте список вложений")}
      error -> error
    end
  end

  def apply!(m, {_, _, _, false}), do: m

  def apply!(m, {gid, keep, files, true}) do
    Repo.query!("SELECT set_bot_files($1,$2,$3,$4,$5,$6)", [
      m.channel_id,
      m.id,
      m.author_id,
      gid,
      keep,
      files
    ])

    {:ok, updated} = Store.fetch(m.channel_id, m.id)
    updated
  end
end
