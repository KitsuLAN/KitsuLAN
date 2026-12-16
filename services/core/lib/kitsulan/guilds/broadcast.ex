defmodule Kitsulan.Guilds.Broadcast do
  @moduledoc """
  Эфир Р422. Процесс сообщества последовательно принимает команды. Временный
  чат, назначения и запреты живут только в рамках одного идентификатора эфира.
  """
  alias Kitsulan.{Error, Snowflake}
  alias Kitsulan.Guilds.{BroadcastLimits, Permissions, Verification, Voice}
  alias Kitsulan.Messages.Commands
  alias Kitsulan.Voice.Connections
  alias Kitsulan.Voice.V1.{BroadcastResponse, BroadcastViewer, BroadcastLine}

  @grace 300_000
  @history 250

  def channel?(state, id), do: match?(%{kind: :broadcast}, state.channels[id])

  def excluded?(state, id, user) do
    case state.voice.stages[id] do
      %{excluded: set} -> MapSet.member?(set, user)
      _ -> false
    end
  end

  defp has(state, id, user, right),
    do: Permissions.has?(Permissions.in_channel(state, user, id), right)

  defp moderates(state, id, room, user),
    do: MapSet.member?(room.appointed, user) or has(state, id, user, :moderate_broadcast)

  defp people(state, id),
    do: for(c <- Connections.all(state), c.confirmed and c.channel_id == id, do: c)

  defp name(c),
    do: if(c.user.display_name in ["", nil], do: c.user.username, else: c.user.display_name)

  defp denied, do: {:error, Error.new(:permission_denied, "действие в эфире недоступно")}
  defp invalid(reason), do: {:error, Error.invalid("broadcast", reason)}

  def run(state, actor, r) do
    id = r.channel_id
    room = state.voice.stages[id]
    conn = Enum.find(Connections.of_user(state, actor), &(&1.confirmed and &1.channel_id == id))
    text = String.trim(r.text)

    cond do
      not channel?(state, id) or is_nil(conn) or excluded?(state, id, actor) ->
        denied()

      r.action == :BROADCAST_ACTION_VIEW ->
        reply(state, actor, conn, r)

      r.action == :BROADCAST_ACTION_START ->
        cond do
          room != nil ->
            invalid("эфир уже идёт")

          not has(state, id, actor, :host_broadcast) ->
            denied()

          String.length(text) not in 1..120 ->
            invalid("нужна тема до 120 символов")

          not BroadcastLimits.can_start?(state, id, actor) ->
            invalid("превышен предел зрителей")

          not BroadcastLimits.reserve(id) ->
            invalid("нет свободного места для эфира на инстансе")

          true ->
            room = %{
              id: Snowflake.next_id(),
              topic: text,
              host: actor,
              deadline: 0,
              reset_revision: 0,
              excluded: MapSet.new(),
              appointed: MapSet.new(),
              joined: MapSet.new(),
              lines: [],
              revision: 0,
              last_post: %{}
            }

            reply(put_in(state.voice.stages[id], room), actor, conn, r)
        end

      room == nil or room.id != r.broadcast_id ->
        invalid("эфир закончился")

      r.action == :BROADCAST_ACTION_END and
          (actor == room.host or moderates(state, id, room, actor)) ->
        {:ok, %BroadcastResponse{}, finish(state, id), []}

      r.action in [
        :BROADCAST_ACTION_APPOINT,
        :BROADCAST_ACTION_DISMISS,
        :BROADCAST_ACTION_EXCLUDE
      ] ->
        target(state, actor, conn, r, room)

      not has(state, id, actor, :read_history) ->
        denied()

      r.action == :BROADCAST_ACTION_JOIN_CHAT ->
        reply(
          put_in(state.voice.stages[id].joined, MapSet.put(room.joined, conn.connection_id)),
          actor,
          conn,
          r
        )

      not MapSet.member?(room.joined, conn.connection_id) ->
        denied()

      r.action == :BROADCAST_ACTION_POST ->
        now = System.system_time(:millisecond)
        delay = max(800, state.channels[id].slowmode_ms)

        cond do
          not has(state, id, actor, :send_messages) ->
            denied()

          byte_size(text) > 4000 or String.length(text) not in 1..1000 ->
            invalid("сообщение от 1 до 1000 символов")

          now - Map.get(room.last_post, actor, 0) < delay ->
            invalid("слишком частые сообщения")

          true ->
            with :ok <- Verification.check(state, actor) do
              line = %BroadcastLine{
                id: Snowflake.next_id(),
                author: name(conn),
                user_id: actor,
                text: text,
                sent_ms: now
              }

              room = %{
                room
                | lines: Enum.take([line | room.lines], @history),
                  revision: line.id,
                  last_post: Map.put(room.last_post, actor, now)
              }

              reply(put_in(state.voice.stages[id], room), actor, conn, r)
            end
        end

      r.action == :BROADCAST_ACTION_KEEP and moderates(state, id, room, actor) ->
        case Enum.find(room.lines, &(&1.id == r.message_id)) do
          nil ->
            invalid("сообщения уже нет")

          %{saved: true} ->
            reply(state, actor, conn, r)

          line ->
            content =
              "Из эфира «#{room.topic}» · #{line.author}\n> " <>
                String.replace(line.text, "\n", "\n> ")

            with {:ok, state, events} <- Commands.keep_broadcast_line(state, actor, id, content) do
              lines =
                Enum.map(room.lines, fn l ->
                  if l.id == line.id, do: %{l | saved: true}, else: l
                end)

              revision = Snowflake.next_id()
              room = %{room | lines: lines, revision: revision, reset_revision: revision}
              reply(put_in(state.voice.stages[id], room), actor, conn, r, events)
            end
        end

      true ->
        denied()
    end
  end

  defp target(state, actor, conn, r, room) do
    id = r.channel_id
    user = r.user_id
    targets = Enum.filter(Connections.of_user(state, user), &(&1.channel_id == id))

    cond do
      user in [actor, room.host] ->
        denied()

      r.action == :BROADCAST_ACTION_DISMISS and actor == room.host ->
        reply(
          put_in(state.voice.stages[id].appointed, MapSet.delete(room.appointed, user)),
          actor,
          conn,
          r
        )

      not Enum.any?(targets, & &1.confirmed) ->
        denied()

      r.action == :BROADCAST_ACTION_APPOINT and actor == room.host ->
        reply(
          put_in(state.voice.stages[id].appointed, MapSet.put(room.appointed, user)),
          actor,
          conn,
          r
        )

      r.action == :BROADCAST_ACTION_EXCLUDE and moderates(state, id, room, actor) and
          not moderates(state, id, room, user) ->
        state = put_in(state.voice.stages[id].excluded, MapSet.put(room.excluded, user))
        state = Enum.reduce(targets, state, &Connections.disconnect(&2, Voice, &1.connection_id))
        reply(state, actor, conn, r)

      true ->
        denied()
    end
  end

  defp reply(state, actor, conn, r, events \\ []) do
    id = r.channel_id

    data =
      case state.voice.stages[id] do
        nil ->
          %BroadcastResponse{}

        room ->
          moderator = moderates(state, id, room, actor)

          joined =
            MapSet.member?(room.joined, conn.connection_id) and
              has(state, id, actor, :read_history)

          unchanged =
            joined and room.id == r.broadcast_id and r.revision == room.revision and
              r.action == :BROADCAST_ACTION_VIEW

          # После сохранения меняется старая строка, поэтому отдаём полный снимок.
          {lines, first} =
            cond do
              not joined or unchanged ->
                {[], 0}

              r.broadcast_id == room.id and r.revision > 0 and r.revision >= room.reset_revision and
                  r.revision < room.revision ->
                fresh = Enum.take_while(room.lines, &(&1.id > r.revision))
                {Enum.reverse(fresh), List.last(room.lines).id}

              true ->
                {Enum.reverse(room.lines), 0}
            end

          viewers =
            if moderator or actor == room.host do
              for c <- people(state, id), c.user_id != actor and c.user_id != room.host do
                %BroadcastViewer{
                  user_id: c.user_id,
                  name: name(c),
                  appointed: MapSet.member?(room.appointed, c.user_id),
                  moderator: moderates(state, id, room, c.user_id)
                }
              end
            else
              []
            end

          %BroadcastResponse{
            broadcast_id: room.id,
            topic: room.topic,
            host_id: room.host,
            return_by_ms: room.deadline,
            moderator: moderator,
            viewers: viewers,
            joined_chat: joined,
            revision: if(joined, do: room.revision, else: 0),
            unchanged: unchanged,
            lines: lines,
            append_from_id: first
          }
      end

    {:ok, data, state, events}
  end

  defp finish(state, id) do
    BroadcastLimits.release(id)
    targets = Enum.filter(Connections.all(state), &(&1.channel_id == id))
    state = Enum.reduce(targets, state, &Connections.disconnect(&2, Voice, &1.connection_id))
    update_in(state.voice.stages, &Map.delete(&1, id))
  end

  def timeout(state, id, event, deadline) do
    case state.voice.stages[id] do
      %{id: ^event, deadline: ^deadline} when deadline > 0 -> finish(state, id)
      _ -> state
    end
  end

  def sync(state, id, room) do
    active = people(state, id)
    host = Enum.find(active, &(&1.user_id == room.host))

    cond do
      not channel?(state, id) or not has(state, id, room.host, :host_broadcast) ->
        finish(state, id)

      true ->
        deadline =
          cond do
            host != nil ->
              0

            room.deadline > 0 ->
              room.deadline

            true ->
              due = System.system_time(:millisecond) + @grace
              Process.send_after(self(), {:broadcast_timeout, id, room.id, due}, @grace)
              due
          end

        joined = MapSet.intersection(room.joined, MapSet.new(active, & &1.connection_id))
        put_in(state.voice.stages[id], %{room | deadline: deadline, joined: joined})
    end
  end
end
