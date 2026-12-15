defmodule Kitsulan.Guilds.Stage do
  @moduledoc """
  Трибуна живёт в процессе сообщества, пока в канале есть люди.
  Заявка, приглашение и согласие привязаны к конкретному подключению.
  """
  alias Kitsulan.{Error, Snowflake}
  alias Kitsulan.Guilds.{Permissions, Voice}
  alias Kitsulan.Voice.Connections

  def update(state, actor, r) do
    channel = r.channel_id
    target = if r.user_id == 0, do: actor, else: r.user_id

    members =
      for c <- Connections.all(state),
          c.confirmed and c.channel_id == channel,
          into: %{},
          do: {c.user_id, c.connection_id}

    mask = Permissions.in_channel(state, actor, channel)

    moderator =
      Permissions.has?(mask, :manage_stage) or
        Enum.all?([:manage_channels, :move_members, :mute_members], &Permissions.has?(mask, &1))

    stage = state.voice.stages[channel]
    topic = String.trim(r.topic)

    cond do
      not match?(%{kind: :stage}, state.channels[channel]) or not Map.has_key?(members, actor) or
          not Map.has_key?(members, target) ->
        {:error, Error.new(:not_found, "участник не на трибуне")}

      r.action in [
        :STAGE_ACTION_START,
        :STAGE_ACTION_EDIT,
        :STAGE_ACTION_END,
        :STAGE_ACTION_INVITE,
        :STAGE_ACTION_PROMOTE_SELF
      ] and not moderator ->
        denied()

      target != actor and
          not (moderator and r.action in [:STAGE_ACTION_INVITE, :STAGE_ACTION_AUDIENCE]) ->
        denied()

      r.action in [:STAGE_ACTION_START, :STAGE_ACTION_EDIT] and String.length(topic) not in 1..120 ->
        {:error, Error.invalid("topic", "нужна тема до 120 символов")}

      r.action == :STAGE_ACTION_START and is_nil(stage) ->
        save(state, channel, %{id: Snowflake.next_id(), topic: topic, roles: %{}})

      is_nil(stage) ->
        {:error, Error.new(:not_found, "трибуна не открыта")}

      r.action == :STAGE_ACTION_EDIT ->
        save(state, channel, %{stage | topic: topic})

      r.action == :STAGE_ACTION_END ->
        state =
          if r.disconnect_all,
            do:
              Enum.reduce(members, state, fn {_, id}, acc ->
                Connections.disconnect(acc, Voice, id)
              end),
            else: state

        {:ok, %{stage_id: 0, topic: ""}, update_in(state.voice.stages, &Map.delete(&1, channel)),
         []}

      true ->
        change(
          state,
          channel,
          stage,
          members[target],
          r.action,
          Permissions.in_channel(state, target, channel)
        )
    end
  end

  defp save(state, channel, stage),
    do:
      {:ok, %{stage_id: stage.id, topic: stage.topic}, put_in(state.voice.stages[channel], stage),
       []}

  defp denied, do: {:error, Error.new(:permission_denied, "нет права на действие на трибуне")}

  defp change(state, channel, stage, id, action, mask) do
    previous = Map.get(stage.roles, id, {:listener, 0})

    next =
      case {action, previous} do
        {:STAGE_ACTION_RAISE, {:listener, _}} ->
          if Permissions.has?(mask, :request_to_speak),
            do: {:request, System.system_time(:millisecond)}

        {:STAGE_ACTION_LOWER, {:request, _}} ->
          {:listener, 0}

        {:STAGE_ACTION_INVITE, {role, _}} when role in [:listener, :request] ->
          {:invite, System.system_time(:millisecond)}

        {:STAGE_ACTION_ACCEPT, {:invite, _}} ->
          {:speaker, 0}

        {:STAGE_ACTION_PROMOTE_SELF, {role, _}} when role in [:listener, :request] ->
          {:speaker, 0}

        {:STAGE_ACTION_AUDIENCE, _} ->
          {:listener, 0}

        _ ->
          nil
      end

    cond do
      is_nil(next) ->
        denied()

      elem(next, 0) in [:invite, :speaker] and not Permissions.has?(mask, :speak) ->
        denied()

      next == {:speaker, 0} and
          Enum.count(stage.roles, fn {_, {role, _}} -> role == :speaker end) >= 50 ->
        {:error, Error.invalid("action", "уже 50 выступающих")}

      true ->
        roles =
          if next == {:listener, 0},
            do: Map.delete(stage.roles, id),
            else: Map.put(stage.roles, id, next)

        save(state, channel, %{stage | roles: roles})
    end
  end

  def role(state, channel, id) do
    case state.voice.stages[channel] do
      %{host: host} ->
        case state.voice.by_id[id] do
          %{user_id: ^host, channel_id: ^channel, confirmed: true} -> {:speaker, 0}
          _ -> {:listener, 0}
        end

      nil ->
        {:listener, 0}

      stage ->
        Map.get(stage.roles, id, {:listener, 0})
    end
  end

  def prune(%{voice: %{stages: stages}} = state) when map_size(stages) == 0, do: state

  def prune(state) do
    {streams, stages} =
      Enum.split_with(state.voice.stages, fn {_, stage} -> Map.has_key?(stage, :host) end)

    state =
      Enum.reduce(streams, state, fn {id, room}, acc ->
        Kitsulan.Guilds.Broadcast.sync(acc, id, room)
      end)

    stages =
      for {channel, stage} <- stages,
          ids =
            for(
              c <- Connections.all(state),
              c.confirmed and c.channel_id == channel,
              do: c.connection_id
            ),
          ids != [],
          into: %{} do
        roles =
          stage.roles
          |> Map.take(ids)
          |> Map.filter(fn {id, {role, _}} ->
            mask = Permissions.in_channel(state, state.voice.by_id[id].user_id, channel)
            Permissions.has?(mask, if(role == :request, do: :request_to_speak, else: :speak))
          end)

        {channel, %{stage | roles: roles}}
      end

    put_in(
      state.voice.stages,
      Map.merge(Map.take(state.voice.stages, Enum.map(streams, &elem(&1, 0))), stages)
    )
  end
end
