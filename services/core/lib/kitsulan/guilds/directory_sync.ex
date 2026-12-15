defmodule Kitsulan.Guilds.DirectorySync do
  @moduledoc "Р418. Лидер получает подписанные страницы, затем атомарно заменяет снимок партнёра."
  use GenServer
  import Ecto.Query
  alias Kitsulan.{Cluster, Repo}
  alias Kitsulan.Guilds.{Directory, DirectoryPeers}
  alias Kitsulan.Home.V1, as: H

  @path "/rpc/kitsulan.home.v1.HomeService/ExchangeDirectory"
  @limit 1_048_576
  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    if DirectoryPeers.origins() != [], do: Process.send_after(self(), :tick, 5000)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, state) do
    if Cluster.leader?() do
      DirectoryPeers.enabled()
      |> Task.async_stream(&pull/1,
        max_concurrency: 4,
        timeout: 30_000,
        on_timeout: :kill_task,
        ordered: false
      )
      |> Stream.run()
    end

    Process.send_after(self(), :tick, 60_000)
    {:noreply, state}
  end

  def expire do
    cutoff = System.system_time(:second) - 300

    old =
      from p in DirectoryPeers,
        where: p.synced_at <= ^cutoff or p.origin not in ^DirectoryPeers.origins(),
        select: p.origin

    {count, _} = Repo.delete_all(from i in "directory_imports", where: i.origin in subquery(old))
    count
  end

  def pull(peer) do
    started = System.system_time(:second)

    with true <- peer.origin in DirectoryPeers.origins(),
         {:ok, rows} <- pages(peer, 0, [], 32, 0) do
      commit(peer, started, rows)
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp pages(_, _, _, 0, _), do: :error

  defp pages(peer, cursor, acc, remaining, minimum_ms) do
    r = DirectoryPeers.request(peer.public_key, cursor, minimum_ms)

    with {:ok, %{status: 200, body: body}} when is_binary(body) and byte_size(body) <= @limit <-
           fetch(peer.origin, r),
         response = H.ExchangeDirectoryResponse.decode(body),
         true <-
           DirectoryPeers.verify(
             peer.public_key,
             DirectoryPeers.answer(r, response.payload),
             response.signature
           ),
         page = H.DirectoryExport.decode(response.payload),
         true <- length(page.listings) <= 48 do
      {rows, last} =
        Enum.reduce(page.listings, {acc, cursor}, fn listing, {rows, prev} ->
          true =
            listing.guild_id in 1..9_223_372_036_854_775_807 and
              (prev == 0 or listing.guild_id < prev)

          {[entry(peer.origin, listing) | rows], listing.guild_id}
        end)

      cond do
        page.next_before_id == 0 ->
          {:ok, rows}

        page.listings != [] and last == page.next_before_id ->
          pages(peer, last, rows, remaining - 1, r.issued_at_ms + 1)

        true ->
          :error
      end
    else
      _ -> :error
    end
  end

  defp fetch(origin, r) do
    options = [
      url: origin <> @path,
      method: :post,
      headers: [{"content-type", "application/proto"}, {"accept-encoding", "identity"}],
      body: H.ExchangeDirectoryRequest.encode(r),
      redirect: false,
      retry: false,
      decode_body: false,
      raw: true,
      connect_options: [timeout: 3000],
      receive_timeout: 5000,
      into: fn {:data, chunk}, {req, resp} ->
        data = (resp.body || "") <> chunk

        if byte_size(data) > @limit,
          do: {:halt, {req, %{resp | body: :oversize}}},
          else: {:cont, {req, %{resp | body: data}}}
      end
    ]

    Req.request(
      Keyword.merge(options, Application.get_env(:kitsulan, :directory_http_options, []))
    )
  end

  # Сохраняем только перечисленные поля. Партнёр не задаёт адрес перехода.
  defp entry(origin, l) do
    true =
      l.details.share_with_partners and String.valid?(l.name) and String.valid?(l.warning_text)

    true = String.length(String.trim(l.name)) in 1..100 and String.length(l.warning_text) <= 200

    false =
      Regex.match?(~r/[\p{Cc}\x{202a}-\x{202e}\x{2066}-\x{2069}]/u, l.name <> l.warning_text)

    {:ok, d} = Directory.details(l.details, l.name)

    details =
      struct!(
        H.DirectoryDetails,
        Map.take(d, [:description, :category, :language, :tags, :share_with_partners])
      )

    listing = %H.DirectoryListing{
      guild_id: l.guild_id,
      name: l.name,
      details: details,
      nsfw: l.nsfw,
      content_warning: l.content_warning,
      warning_text: if(l.content_warning, do: l.warning_text, else: "")
    }

    %{
      origin: origin,
      guild_id: l.guild_id,
      category: d.category,
      language: d.language,
      search_text: d.search_text,
      listing: H.DirectoryListing.encode(listing)
    }
  end

  defp commit(peer, time, rows) do
    Repo.transaction(fn ->
      {n, _} =
        Repo.update_all(
          from(p in DirectoryPeers,
            where:
              p.origin == ^peer.origin and p.version == ^peer.version and p.synced_at <= ^time
          ),
          set: [synced_at: time]
        )

      if n == 0, do: Repo.rollback(:disconnected)
      ids = Enum.map(rows, & &1.guild_id)

      Repo.delete_all(
        from i in "directory_imports", where: i.origin == ^peer.origin and i.guild_id not in ^ids
      )

      Repo.insert_all("directory_imports", rows,
        on_conflict: {:replace, [:category, :language, :search_text, :listing]},
        conflict_target: [:origin, :guild_id]
      )

      length(rows)
    end)
  end
end
