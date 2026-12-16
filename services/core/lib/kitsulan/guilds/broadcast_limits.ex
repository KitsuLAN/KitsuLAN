defmodule Kitsulan.Guilds.BroadcastLimits do
  @moduledoc """
  А8. Эфир принадлежит процессу сообщества до завершения, включая ожидание
  ведущего. Registry освобождает место и при аварийном завершении процесса.
  """
  alias Kitsulan.{BroadcastRegistry, Cluster, Instance}
  alias Kitsulan.Voice.Connections

  def reserve(channel_id) do
    nodes = Enum.uniq([node() | Enum.map(Cluster.members(), & &1.node)])

    # Считаем и без предела, чтобы его можно было включить во время эфира.
    result =
      :global.trans(
        {__MODULE__, self()},
        fn ->
          limit = Instance.settings().max_broadcasts
          counts = :erpc.multicall(nodes, Registry, :count, [BroadcastRegistry], 2_000)

          with true <- Enum.all?(counts, &match?({:ok, n} when is_integer(n), &1)),
               true <- limit == 0 or Enum.sum(for {:ok, n} <- counts, do: n) < limit,
               {:ok, _} <- Registry.register(BroadcastRegistry, channel_id, nil) do
            :ok
          else
            _ -> :full
          end
        end,
        nodes,
        2
      )

    result == :ok
  end

  def release(channel_id), do: Registry.unregister(BroadcastRegistry, channel_id)

  # До старта одно дополнительное место может занять будущий ведущий.
  # Во время эфира это место сохраняется за ним и при переподключении.
  def admits?(state, id, user, may_host) do
    limit = Instance.settings().max_broadcast_viewers

    host =
      case state.voice.stages[id] do
        %{host: host} -> host
        _ -> nil
      end

    inside = for c <- Connections.all(state), c.channel_id == id, do: c.user_id

    cond do
      limit == 0 or user == host or user in inside -> true
      host != nil -> Enum.count(inside, &(&1 != host)) < limit
      length(inside) < limit -> true
      length(inside) > limit -> false
      true -> may_host.(user) or Enum.any?(inside, may_host)
    end
  end

  def can_start?(state, id, actor) do
    limit = Instance.settings().max_broadcast_viewers
    limit == 0 or Connections.count_in(state, id, actor) <= limit
  end
end
