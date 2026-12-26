defmodule Kitsulan.BotUploadParts do
  @moduledoc "Части загрузки бота. В PostgreSQL только план и хеши, байты в отдельном пространстве Kitsunebi."
  import Ecto.Query
  alias Kitsulan.{BotAPI, Files, Instance, Repo, Secret}

  @mib 1024 * 1024
  def part_size(size) when size <= 10 * @mib, do: nil

  def part_size(size) do
    units = ceil_div(size, @mib)
    max(10, max(min(64, ceil_div(units, 20)), ceil_div(units, 10_000))) * @mib
  end

  defp ceil_div(a, b), do: div(a + b - 1, b)

  def plan(base, info, put, nil),
    do: Map.merge(info, %{upload_mode: "singlepart", upload_url: base <> "/uploads/" <> put})

  def plan(base, info, put, size) do
    ticket = Secret.hash(info.upload_filename)

    keys =
      for n <- 1..ceil_div(info.file_size, size) do
        key = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

        {%{
           ticket: ticket,
           number: n,
           size: min(size, info.file_size - (n - 1) * size),
           put_key: Secret.hash(key)
         }, %{part_number: n, upload_url: base <> "/uploads/p_" <> key}}
      end

    {rows, parts} = Enum.unzip(keys)
    for batch <- Enum.chunk_every(rows, 1000), do: Repo.insert_all("bot_upload_parts", batch)
    Map.merge(info, %{upload_mode: "multipart", upload_id: put, part_size: size, parts: parts})
  end

  defp pending do
    from p in "bot_upload_parts",
      join: u in "bot_uploads",
      on: p.ticket == u.ticket,
      where: is_nil(u.blob) and u.expires_at > fragment("now()")
  end

  def lookup(key) do
    q =
      from [p, u] in pending(),
        join: r in "roles",
        on: r.id == u.role_id,
        where: p.put_key == ^Secret.hash(key),
        select: %{
          actor: {r.bot_id, u.token_hash},
          cid: u.channel_id,
          role: u.role_id,
          size: p.size,
          part: p.put_key,
          total: u.size,
          checksum: p.checksum
        }

    with %{role: role} = slot <- Repo.one(q),
         true <- slot.total <= Instance.limits().max_attachment_bytes,
         {:ok, {gid, ^role}} <- BotAPI.channel(slot.actor, slot.cid, {:upload, nil}) do
      {:ok, Map.put(slot, :gid, gid)}
    else
      _ -> :missing
    end
  end

  defp namespace(gid), do: "kitsulan:bot-parts:#{gid}"

  def store(slot, path) do
    sum =
      File.stream!(path, 262_144, [])
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()

    cond do
      slot.checksum == sum ->
        :ok

      slot.checksum != nil ->
        :invalid

      true ->
        with {:ok, hash} <- Files.put_webhook(namespace(slot.gid), path, slot.size),
             {:ok, {_, role}} when role == slot.role <-
               BotAPI.channel(slot.actor, slot.cid, {:upload, nil}) do
          q = from [p, _] in pending(), where: p.put_key == ^slot.part

          case Repo.update_all(from([p, _] in q, where: is_nil(p.blob)),
                 set: [blob: hash, checksum: sum]
               ) do
            {1, _} ->
              :ok

            _ ->
              if Repo.exists?(from [p, _] in q, where: p.checksum == ^sum),
                do: :ok,
                else: :invalid
          end
        else
          {:error, _} = error -> error
          _ -> :invalid
        end
    end
  end

  def finish(actor, cid, action, uploads) when is_list(uploads) and length(uploads) in 1..10 do
    with {:ok, {gid, role}} <- BotAPI.channel(actor, cid, {:upload, nil}),
         rows = Enum.map(uploads, &find(&1, cid, role, elem(actor, 1))),
         true <- Enum.all?(rows, &is_map/1) and Enum.uniq_by(rows, & &1.ticket) == rows do
      case action do
        "abort" -> abort(rows)
        "complete" -> complete(rows, actor, gid, cid, role)
      end
    else
      false -> :invalid
      e -> e
    end
  end

  def finish(_, _, _, _), do: :invalid

  defp find(
         %{
           "upload_filename" => <<name::binary-size(43)>>,
           "upload_id" => <<id::binary-size(43)>>
         },
         cid,
         role,
         token
       ) do
    Repo.one(
      from u in "bot_uploads",
        where:
          u.ticket == ^Secret.hash(name) and u.put_key == ^Secret.hash(id) and
            u.channel_id == ^cid and u.role_id == ^role and u.token_hash == ^token and
            not is_nil(u.part_size) and
            not u.used and u.expires_at > fragment("now()"),
        select: %{ticket: u.ticket, size: u.size, part_size: u.part_size, blob: u.blob}
    )
  end

  defp find(_, _, _, _), do: nil

  defp abort(rows) do
    ids = Enum.map(rows, & &1.ticket)

    Repo.transaction(fn ->
      {n, _} =
        Repo.delete_all(from u in "bot_uploads", where: u.ticket in ^ids and is_nil(u.blob))

      if n != length(ids), do: Repo.rollback(:invalid)
    end)
  end

  defp complete(rows, actor, gid, cid, role) do
    limit = Instance.limits().max_attachment_bytes

    plans =
      for row <- rows do
        parts =
          if is_nil(row.blob) do
            Repo.all(
              from p in "bot_upload_parts",
                where: p.ticket == ^row.ticket and not is_nil(p.blob),
                order_by: p.number,
                select: %{blob: p.blob, size: p.size, checksum: p.checksum}
            )
          end

        {row, parts}
      end

    if Enum.all?(plans, fn {r, p} ->
         r.size <= limit and (is_nil(p) or length(p) == ceil_div(r.size, r.part_size))
       end) do
      Enum.reduce_while(plans, {:ok, :done}, fn
        {_, nil}, acc ->
          {:cont, acc}

        {row, parts}, acc ->
          case assemble(row, parts, actor, gid, cid, role) do
            :ok -> {:cont, acc}
            error -> {:halt, error}
          end
      end)
    else
      :invalid
    end
  end

  defp assemble(row, parts, actor, gid, cid, role) do
    q =
      from u in "bot_uploads",
        where: u.ticket == ^row.ticket and is_nil(u.blob) and u.expires_at > fragment("now()")

    free =
      from u in q,
        where: is_nil(u.assembling_at) or u.assembling_at < fragment("now()-interval '5 minutes'")

    lease = DateTime.utc_now()

    case Repo.update_all(free, set: [assembling_at: lease]) do
      {1, _} ->
        owned = from u in q, where: u.assembling_at == ^lease

        try do
          with {:ok, hash} <-
                 Files.join_bot_parts(namespace(gid), Files.namespace(gid, cid), parts, row.size),
               {:ok, {^gid, ^role}} <- BotAPI.channel(actor, cid, {:upload, nil}),
               {1, _} <- Repo.update_all(owned, set: [blob: hash, assembling_at: nil]) do
            :ok
          else
            {:error, _} = e -> e
            _ -> :invalid
          end
        after
          Repo.update_all(owned, set: [assembling_at: nil])
        end

      _ ->
        :invalid
    end
  end
end
