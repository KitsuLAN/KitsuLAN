defmodule Kitsulan.Push.Delivery do
  @moduledoc "Р404. Очередь Web Push обрабатывает лидер кластера. В очереди только ссылки на сообщения."
  use GenServer
  import Ecto.Query
  alias Kitsulan.{Cluster, Messages, Presence, Relationships, Repo, Settings}
  alias Kitsulan.Identity.{Device, User}
  alias Kitsulan.Messages.{Message, ReadState}
  alias Kitsulan.Push.Web
  alias Kitsulan.Settings.NotificationSetting
  alias Kitsulan.Threads.{Thread, Member}
  alias Kitsulan.Guilds.{Channel, Guild, Mature}

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  @impl true
  def init(_) do
    if Web.config(), do: Process.send_after(self(), :tick, 2000)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, state) do
    if Cluster.leader?(), do: drain()
    Process.send_after(self(), :tick, 2000)
    {:noreply, state}
  end

  def drain do
    now = DateTime.utc_now()
    Repo.delete_all(from j in "web_push_jobs", where: j.expires <= ^now)

    jobs =
      Repo.all(
        from j in "web_push_jobs",
          join: s in "web_push_subscriptions",
          on: j.device_id == s.device_id,
          join: d in Device,
          on: d.id == j.device_id,
          where: j.due <= ^now,
          order_by: j.due,
          limit: 50,
          select: %{
            did: j.device_id,
            uid: d.user_id,
            channel: j.channel_id,
            guild: j.guild_id,
            id: j.message_id,
            attempts: j.attempts,
            fingerprint: s.fingerprint
          }
      )

    Enum.each(jobs, &deliver/1)
    length(jobs)
  end

  defp deliver(job) do
    q =
      from j in "web_push_jobs",
        where:
          j.device_id == ^job.did and j.channel_id == ^job.channel and j.message_id == ^job.id

    case attempt(job) do
      :gone ->
        Repo.delete_all(
          from s in "web_push_subscriptions",
            where: s.device_id == ^job.did and s.fingerprint == ^job.fingerprint
        )

      :retry when job.attempts < 3 ->
        due = DateTime.add(DateTime.utc_now(), Enum.at([10, 60, 120], job.attempts), :second)
        Repo.update_all(q, set: [due: due], inc: [attempts: 1])

      _ ->
        Repo.delete_all(q)
    end
  end

  defp attempt(j) do
    with false <- Presence.connected?(j.uid),
         false <- Settings.chosen_presence(j.uid) == :do_not_disturb,
         %{author_id: author} = msg when is_integer(author) and author != j.uid <- message(j),
         false <- Relationships.blocked_between?(author, j.uid),
         :ok <- Messages.authorize(j.guild || 0, j.uid, j.channel, [:view_channel, :read_history]),
         {:ok, preview} <- allowed(j),
         %{sealed: sealed, preview: opted} <- current(j),
         cfg = Web.config(),
         <<client::binary-size(65), auth::binary-size(16), endpoint::binary>> <-
           Web.open(cfg, j.did, sealed),
         origin when is_binary(origin) <- Web.origin(endpoint) do
      body = Web.encrypt(client, auth, payload(msg, preview and opted))

      headers = [
        {"authorization", Web.authorization(cfg, origin)},
        {"ttl", "60"},
        {"content-encoding", "aes128gcm"},
        {"content-type", "application/octet-stream"}
      ]

      options = [
        url: endpoint,
        method: :post,
        headers: headers,
        body: body,
        redirect: false,
        retry: false,
        receive_timeout: 5000,
        connect_options: [timeout: 3000],
        decode_body: false
      ]

      case Req.request(
             Keyword.merge(options, Application.get_env(:kitsulan, :web_push_http_options, []))
           ) do
        {:ok, %{status: status}} when status in [404, 410] -> :gone
        {:ok, %{status: status}} when status in [408, 429] or status >= 500 -> :retry
        {:ok, _} -> :done
        _ -> :retry
      end
    else
      _ -> :skip
    end
  rescue
    # Не записывать исключение HTTP с адресом подписки.
    _ -> :retry
  end

  defp message(j) do
    Repo.one(
      from m in Message,
        join: r in ReadState,
        on: r.channel_id == m.channel_id and r.user_id == ^j.uid,
        where:
          m.channel_id == ^j.channel and m.id == ^j.id and m.kind == :default and
            r.last_read_message_id < m.id,
        select: %{
          author_id: m.author_id,
          content: m.content,
          plain: is_nil(m.forward) and not m.has_file
        }
    )
  end

  defp current(j) do
    now = DateTime.utc_now()

    Repo.one(
      from s in "web_push_subscriptions",
        join: job in "web_push_jobs",
        on:
          job.device_id == s.device_id and job.channel_id == ^j.channel and
            job.message_id == ^j.id and job.expires > ^now,
        join: d in Device,
        on: d.id == s.device_id,
        join: u in User,
        on: u.id == d.user_id,
        where:
          s.device_id == ^j.did and s.fingerprint == ^j.fingerprint and is_nil(d.revoked_at) and
            is_nil(d.reactivation_until),
        where:
          is_nil(u.self_disabled_at) and is_nil(u.deactivated_at) and is_nil(u.deleted_at) and
            is_nil(u.deletion_at),
        select: map(s, [:sealed, :preview])
    )
  end

  defp muted?(s),
    do: s.muted and (is_nil(s.muted_until) or DateTime.after?(s.muted_until, DateTime.utc_now()))

  defp allowed(j) do
    thread = if j.guild, do: Repo.get(Thread, j.channel)
    membership = if thread, do: Repo.get_by(Member, thread_id: j.channel, user_id: j.uid)
    channel = if j.guild, do: Repo.get(Channel, if(thread, do: thread.parent_id, else: j.channel))
    ids = Enum.reject([j.channel, channel && channel.id, channel && channel.parent_id], &is_nil/1)
    q = from n in NotificationSetting, where: n.user_id == ^j.uid

    q =
      if j.guild,
        do:
          from(n in q,
            where: n.guild_id == ^j.guild and (is_nil(n.channel_id) or n.channel_id in ^ids)
          ),
        else: from(n in q, where: is_nil(n.guild_id) and n.channel_id == ^j.channel)

    cond do
      j.guild && !channel ->
        :skip

      membership && (membership.notify == :none or muted?(membership)) ->
        :skip

      Enum.any?(Repo.all(q), &(&1.level == :none or muted?(&1))) ->
        :skip

      is_nil(channel) ->
        {:ok, true}

      true ->
        guild = Repo.get!(Guild, j.guild)
        {:ok, not (Mature.adult?(guild, channel) or Mature.warned?(guild, channel))}
    end
  end

  defp payload(msg, preview) do
    generic = Jason.encode!(%{kitsulan: 1})

    if preview and msg.plain and msg.content != "" and not String.contains?(msg.content, "||") do
      name = Repo.one(from u in User, where: u.id == ^msg.author_id, select: u.display_name)
      json = Jason.encode!(%{kitsulan: 1, author: name, body: String.slice(msg.content, 0, 120)})
      if byte_size(json) <= 1023, do: json, else: generic
    else
      generic
    end
  end
end
