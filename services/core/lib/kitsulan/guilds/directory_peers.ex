defmodule Kitsulan.Guilds.DirectoryPeers do
  @moduledoc "Р418. Обмен локальными публикациями только с явно подтверждёнными партнёрами."
  use Ecto.Schema
  import Ecto.Query
  alias Kitsulan.{Audit, Error, RateLimit, Repo, Snowflake}
  alias Kitsulan.Guilds.{Directory, Guild}
  alias Kitsulan.Home.V1, as: H
  alias Kitsulan.Instance.Key

  @primary_key {:origin, :string, autogenerate: false}
  schema "directory_peers" do
    field :public_key, :binary
    field :version, :integer
    field :synced_at, :integer, default: 0
    field :last_request, :integer, default: 0
  end

  @page 48
  @ttl 300
  @max_id 9_223_372_036_854_775_807
  def origins do
    Application.get_env(:kitsulan, :directory_origins, "")
    |> String.split(",", trim: true)
    |> Enum.map(&(String.trim(&1) |> String.downcase() |> String.trim_trailing("/")))
    |> Enum.uniq()
    |> Enum.filter(fn origin ->
      byte_size(origin) <= 270 and
        Regex.match?(~r/\Ahttps:\/\/[a-z0-9][a-z0-9.-]*(?::[0-9]{1,5})?\z/, origin) and
        match?({:ok, %URI{port: p}} when p in 1..65535, URI.new(origin))
    end)
  end

  defp hex(bytes), do: Base.encode16(bytes, case: :lower)

  def settings do
    allowed = origins()
    configured = Map.new(Repo.all(__MODULE__), &{&1.origin, &1})

    peers =
      for url <- Enum.sort(Enum.uniq(allowed ++ Map.keys(configured))) do
        row = Map.get(configured, url)

        %H.DirectoryPeer{
          origin: url,
          allowed: url in allowed,
          version: (row && row.version) || 0,
          public_key: (row && hex(row.public_key)) || "",
          synced_at: (row && row.synced_at) || 0
        }
      end

    %H.ListDirectoryPeersResponse{public_key: hex(Key.public_key()), peers: peers}
  end

  def configure(uid, r) do
    invalid = Error.invalid("peer", "Сверьте адрес и открытый ключ партнёра")

    Repo.transaction(fn ->
      row = Repo.one(from p in __MODULE__, where: p.origin == ^r.origin, lock: "FOR UPDATE")

      current = if row, do: row.version, else: 0

      if current != r.version,
        do: Repo.rollback(Error.new(:conflict, "Обновите список", reason: :version_changed))

      cond do
        row && r.public_key == "" ->
          Repo.delete!(row)

        row || r.origin not in origins() ->
          Repo.rollback(invalid)

        true ->
          with {:ok, <<_::256>> = key} <- Base.decode16(r.public_key, case: :mixed),
               true <- key != Key.public_key() and key != <<0::256>> do
            {count, _} =
              Repo.insert_all(
                __MODULE__,
                [%{origin: r.origin, public_key: key, version: Snowflake.next_id()}],
                on_conflict: :nothing
              )

            if count != 1, do: Repo.rollback(invalid)
          else
            _ -> Repo.rollback(invalid)
          end
      end

      Audit.instance!({:rpc, uid}, %{
        kind: "directory.partner",
        changes: %{
          "origin" => [row && row.origin, if(row, do: nil, else: r.origin)],
          "key" => [row && hex(row.public_key), r.public_key]
        }
      })

      :ok
    end)
  end

  def enabled, do: Repo.all(from p in __MODULE__, where: p.origin in ^origins())

  # Подписи запроса и ответа имеют разные домены. Подписываем фиксированные
  # поля и хеш точных байтов ответа, без повторной сериализации Protobuf.
  def challenge(r, target) do
    <<"KitsuLAN.Directory.v1.request", 0, r.public_key::binary-size(32), target::binary-size(32),
      r.issued_at_ms::signed-64, r.nonce::binary-size(32), r.before_id::64>>
  end

  def answer(r, payload),
    do:
      <<"KitsuLAN.Directory.v1.response", 0, r.signature::binary-size(64),
        :crypto.hash(:sha256, payload)::binary>>

  def request(key, cursor, minimum_ms \\ 0) do
    r = %H.ExchangeDirectoryRequest{
      public_key: Key.public_key(),
      issued_at_ms: max(System.system_time(:millisecond), minimum_ms),
      nonce: :crypto.strong_rand_bytes(32),
      before_id: cursor
    }

    %{r | signature: Key.sign(challenge(r, key))}
  end

  def verify(key, body, sig) when byte_size(sig) == 64,
    do: :crypto.verify(:eddsa, :none, body, sig, [key, :ed25519])

  def verify(_, _, _), do: false

  def exchange(r, ip) do
    with :ok <- RateLimit.allow({:directory_peer, ip}, 120, 60_000, 40),
         true <-
           byte_size(r.public_key) == 32 and byte_size(r.nonce) == 32 and r.before_id <= @max_id and
             abs(r.issued_at_ms - System.system_time(:millisecond)) <= 60_000,
         %{} = peer <-
           Repo.one(
             from p in __MODULE__, where: p.public_key == ^r.public_key and p.origin in ^origins()
           ),
         true <- verify(peer.public_key, challenge(r, Key.public_key()), r.signature),
         {1, _} <-
           Repo.update_all(
             from(p in __MODULE__,
               where:
                 p.version == ^peer.version and p.origin == ^peer.origin and
                   p.last_request < ^r.issued_at_ms
             ),
             set: [last_request: r.issued_at_ms]
           ) do
      payload = export_page(r.before_id)

      {:ok,
       %H.ExchangeDirectoryResponse{payload: payload, signature: Key.sign(answer(r, payload))}}
    else
      _ -> {:error, Error.new(:permission_denied, "Обмен недоступен")}
    end
  end

  defp export_page(before_id) do
    # Импортированные строки никогда не попадают в экспорт.
    query =
      from d in Directory,
        join: g in Guild,
        on: g.id == d.guild_id,
        where: is_nil(g.deleted_at) and d.status == :approved and d.share_with_partners,
        order_by: [desc: d.guild_id],
        limit: @page + 1,
        select: {d, g.name, g.nsfw, g.content_warning, g.content_warning_text}

    query = if before_id == 0, do: query, else: where(query, [d], d.guild_id < ^before_id)
    {rows, rest} = Enum.split(Repo.all(query), @page)

    listings =
      for {d, name, nsfw, warning, text} <- rows do
        %H.DirectoryListing{
          guild_id: d.guild_id,
          name: name,
          nsfw: nsfw,
          content_warning: warning,
          warning_text: if(warning, do: text, else: ""),
          details: %H.DirectoryDetails{
            description: d.description,
            category: d.category,
            language: d.language,
            tags: d.tags,
            share_with_partners: true
          }
        }
      end

    H.DirectoryExport.encode(%H.DirectoryExport{
      listings: listings,
      next_before_id: if(rest == [], do: 0, else: List.last(listings).guild_id)
    })
  end

  def search(r, q, lang) do
    cutoff = System.system_time(:second) - @ttl

    base =
      from i in "directory_imports",
        join: p in __MODULE__,
        on: i.origin == p.origin,
        where: p.origin in ^origins() and p.synced_at > ^cutoff,
        order_by: [desc: i.id],
        limit: 25,
        select: {i.id, i.origin, i.listing}

    base = if r.before_id > 0, do: where(base, [i], i.id < ^r.before_id), else: base

    base =
      if q != "",
        do: where(base, [i], fragment("strpos(?, ?) > 0", i.search_text, ^q)),
        else: base

    base = if lang != "", do: where(base, [i], i.language == ^lang), else: base
    base = if r.category != "", do: where(base, [i], i.category == ^r.category), else: base
    {rows, rest} = Enum.split(Repo.all(base), 24)

    cards =
      for {_, origin, bytes} <- rows do
        l = H.DirectoryListing.decode(bytes)

        data =
          Map.take(l, [:guild_id, :name, :nsfw, :content_warning, :warning_text])
          |> Map.merge(%{partner_origin: origin, joinable: false, member: false})

        {data, Map.merge(Map.from_struct(l.details), %{status: :approved, version: 0})}
      end

    {:ok, cards, if(rest == [], do: 0, else: elem(List.last(rows), 0))}
  end
end
