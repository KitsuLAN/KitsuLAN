defmodule Kitsulan.BotUploads do
  @moduledoc "Короткая резервация файла бота. Ссылку в Kitsunebi берём только перед публикацией."
  import Ecto.Query
  alias Kitsulan.{BotAPI, Error, Files, Instance, Repo, Secret}

  @ttl 900
  @pending 50
  defp key, do: Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  defp invalid, do: Error.invalid("attachments", "Загрузка недоступна или срок истёк")

  def reserve({_, digest} = actor, cid, items, base) do
    limits = Instance.limits()

    with true <-
           is_list(items) and length(items) in 1..min(10, limits.max_attachments_per_message),
         true <- Enum.all?(items, &valid?(&1, limits.max_attachment_bytes)),
         true <- Enum.uniq_by(items, &to_string(&1["id"])) == items,
         true <- Enum.uniq_by(items, & &1["filename"]) == items,
         {:ok, {_, role}} <- BotAPI.channel(actor, cid, {:upload, nil}) do
      Repo.transaction(fn ->
        if !Repo.one(from r in "roles", where: r.id == ^role, select: r.id, lock: "FOR UPDATE"),
          do: Repo.rollback(invalid())

        pending =
          Repo.one(
            from u in "bot_uploads",
              where: u.role_id == ^role and not u.used and u.expires_at > fragment("now()"),
              select: count()
          )

        if pending + length(items) > @pending, do: Repo.rollback(invalid())
        expires = DateTime.add(DateTime.utc_now(), @ttl)

        for f <- items do
          ticket = key()
          put = key()
          part_size = Kitsulan.BotUploadParts.part_size(f["file_size"])

          Repo.insert_all("bot_uploads", [
            %{
              ticket: Secret.hash(ticket),
              put_key: Secret.hash(put),
              part_size: part_size,
              role_id: role,
              token_hash: digest,
              channel_id: cid,
              filename: f["filename"],
              size: f["file_size"],
              expires_at: expires
            }
          ])

          info = %{
            id: f["id"],
            filename: f["filename"],
            file_size: f["file_size"],
            content_type: MIME.from_path(f["filename"]),
            upload_filename: ticket
          }

          Kitsulan.BotUploadParts.plan(base, info, put, part_size)
        end
      end)
    else
      false -> :invalid
      e -> e
    end
  end

  defp valid?(%{"id" => id, "filename" => name, "file_size" => size}, limit) do
    (id in 0..9 or (is_binary(id) and id in ~w(0 1 2 3 4 5 6 7 8 9))) and
      is_integer(size) and size > 0 and size <= limit and is_binary(name) and
      byte_size(name) in 1..255 and
      not Regex.match?(~r/[\p{Cc}\\\/]/u, name)
  end

  defp valid?(_, _), do: false

  def lookup("p_" <> <<key::binary-size(43)>>), do: Kitsulan.BotUploadParts.lookup(key)

  def lookup(<<key::binary-size(43)>>) do
    q =
      from u in "bot_uploads",
        join: r in "roles",
        on: r.id == u.role_id,
        where:
          u.put_key == ^Secret.hash(key) and is_nil(u.part_size) and is_nil(u.blob) and
            u.expires_at > fragment("now()"),
        select: %{
          actor: {r.bot_id, u.token_hash},
          cid: u.channel_id,
          size: u.size,
          role: u.role_id,
          key: u.put_key
        }

    with %{role: role} = slot <- Repo.one(q),
         true <- slot.size <= Instance.limits().max_attachment_bytes,
         {:ok, {gid, ^role}} <- BotAPI.channel(slot.actor, slot.cid, {:upload, nil}) do
      {:ok, Map.put(slot, :gid, gid)}
    else
      _ -> :missing
    end
  end

  def lookup(_), do: :missing

  def store(%{part: _} = slot, path), do: Kitsulan.BotUploadParts.store(slot, path)

  def store(slot, path) do
    ns = Files.namespace(slot.gid, slot.cid)

    q =
      from u in "bot_uploads",
        where: u.put_key == ^slot.key and is_nil(u.blob) and u.expires_at > fragment("now()")

    # Два одновременных PUT не должны оба отправить данные в Kitsunebi.
    lease = Secret.hash(key())

    case Repo.update_all(q, set: [put_key: lease]) do
      {1, _} ->
        owned =
          from u in "bot_uploads", where: u.put_key == ^lease and u.expires_at > fragment("now()")

        with {:ok, hash} <- Files.put_webhook(ns, path, slot.size),
             {:ok, {_, role}} when role == slot.role <-
               BotAPI.channel(slot.actor, slot.cid, {:upload, nil}),
             {1, _} <- Repo.update_all(owned, set: [blob: hash]) do
          :ok
        else
          error ->
            Repo.update_all(owned, set: [put_key: slot.key])
            if match?({:error, _}, error), do: error, else: :missing
        end

      _ ->
        :missing
    end
  end

  def resolve([], _, _, _), do: {:ok, []}

  def resolve(files, {_, digest}, cid, role) do
    ids = for %{ticket: ticket} <- files, do: ticket

    rows =
      Repo.all(
        from u in "bot_uploads",
          where:
            u.ticket in ^ids and u.channel_id == ^cid and u.role_id == ^role and
              u.token_hash == ^digest and not u.used and not is_nil(u.blob) and
              u.expires_at > fragment("now()"),
          select: {u.ticket, {u.filename, u.blob, u.size}}
      )

    index = Map.new(rows)

    if length(ids) == length(rows) and
         Enum.all?(files, fn f ->
           not Map.has_key?(f, :ticket) or
             (elem(index[f.ticket], 0) == f.name and
                f.declared in [
                  :unspecified,
                  elem(index[f.ticket], 2),
                  to_string(elem(index[f.ticket], 2))
                ])
         end) do
      {:ok,
       Enum.map(files, fn
         %{ticket: key} = f -> Map.put(f, :stored_hash, elem(index[key], 1))
         f -> f
       end)}
    else
      :invalid
    end
  end

  # Выполняется в транзакции сообщения. Повтор по nonce сюда не попадает.
  def consume!([]), do: :ok

  def consume!(ids) do
    q =
      from u in "bot_uploads",
        where: u.ticket in ^ids and not u.used and u.expires_at > fragment("now()")

    if elem(Repo.update_all(q, set: [used: true]), 0) != length(ids), do: Repo.rollback(invalid())
  end

  def sweep do
    Repo.delete_all(from u in "bot_uploads", where: u.expires_at <= fragment("now()")) |> elem(0)
  end
end
