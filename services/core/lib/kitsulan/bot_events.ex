defmodule Kitsulan.BotEvents do
  @moduledoc """
  Р415. Подписки :pg принадлежат сессии бота и переживают разрыв WebSocket.
  Снимок сообщения берётся из события, без чтения истории или вложений.
  Процесс сообщества отсекает закрытые каналы перед рассылкой, сессия
  повторно проверяет установку и канал непосредственно перед выдачей.
  """
  import Ecto.Query
  alias Kitsulan.{BotAPI, Repo}
  alias Kitsulan.Messages.Message

  def subscribe(app), do: :pg.join(__MODULE__, {:app, app}, self())
  def refresh(app), do: notify({:app, app}, :bot_refresh)

  def snapshots({uid, _} = actor) do
    ids =
      Repo.all(
        from i in "guild_bots",
          join: b in "application_bots",
          on: i.application_id == b.application_id,
          where: b.bot_id == ^uid,
          select: i.guild_id
      )

    for id <- ids, {:ok, guild} <- [BotAPI.snapshot(actor, id)], into: %{}, do: {id, guild}
  end

  def update(old, new) do
    for gid <- MapSet.difference(old, new), do: :pg.leave(__MODULE__, {:guild, gid}, self())
    for gid <- MapSet.difference(new, old), do: :pg.join(__MODULE__, {:guild, gid}, self())
  end

  def watch_threads(old, new) do
    for gid <- MapSet.difference(old, new), do: :pg.leave(__MODULE__, {:threads, gid}, self())
    for gid <- MapSet.difference(new, old), do: :pg.join(__MODULE__, {:threads, gid}, self())
  end

  def watch_direct(uid), do: :pg.join(__MODULE__, {:bot_direct, uid}, self())

  def direct(users, events) do
    for uid <- users, pid <- :pg.get_members(__MODULE__, {:bot_direct, uid}), event <- events do
      case event do
        {op, m, _, _} when op in [:message_created, :message_updated] ->
          send(pid, {:bot_direct, m.channel_id, op, snapshot(m)})

        {:messages_deleted, cid, ids, _} ->
          send(pid, {:bot_direct, cid, :deleted, ids})

        _ ->
          :ok
      end
    end
  end

  defp snapshot(m),
    do:
      struct(
        Message,
        Map.take(m, [
          :channel_id,
          :id,
          :author_id,
          :content,
          :inserted_at,
          :edited_at,
          :webhook,
          :mention_everyone,
          :pinned_at
        ])
      )

  def publish(_, []), do: :ok

  def publish(state, events) do
    gid = state.guild.id

    if :permissions_changed in events or Enum.any?(events, &match?({:channel_deleted, _}, &1)) do
      notify({:threads, gid}, {:bot_threads_changed, gid})
    end

    for {op, %{kind: k, id: id}}
        when op in [:thread_created, :thread_updated, :thread_removed] and
               k in [:public, :announcement] <- events do
      notify({:threads, gid}, {:bot_thread, gid, id, op})
    end

    case :pg.get_members(__MODULE__, {:guild, gid}) do
      [] ->
        :ok

      sockets ->
        for event <- events do
          case event do
            {op, m, _, _} when op in [:message_created, :message_updated] ->
              if BotAPI.candidate?(state, m.channel_id) do
                payload = snapshot(m)
                for pid <- sockets, do: send(pid, {:bot_event, gid, m.channel_id, op, payload})
              end

            {:messages_deleted, cid, ids, _} ->
              if BotAPI.candidate?(state, cid) do
                for pid <- sockets, do: send(pid, {:bot_event, gid, cid, :deleted, ids})
              end

            {:guild_deleted, ^gid} ->
              for pid <- sockets, do: send(pid, :bot_refresh)

            _ ->
              :ok
          end
        end
    end
  end

  defp notify(group, payload) do
    for pid <- :pg.get_members(__MODULE__, group), do: send(pid, payload)
  end
end
