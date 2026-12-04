defmodule Kitsulan.Guilds.Permissions do
  @moduledoc """
  Права участника — чистые функции над `Kitsulan.Guilds.State`, без базы.

  Порядок как в Discord:

  1. База — права @everyone и всех ролей участника (ИЛИ).
  2. Владелец и роль с `administrator` — все права, переопределения не
     действуют.
  3. В канале — переопределения: @everyone, затем все роли участника вместе
     (сначала их запреты, потом разрешения), затем сам участник. У канала без
     своих переопределений действуют переопределения его категории (Р34).
  4. Нет `view_channel` в канале — нет и остальных прав в нём.

  Иерархия: роль сильнее, если её `position` больше. Управлять ролью или
  участником можно, только если своя высшая роль выше; владелец выше всех.
  """

  import Bitwise

  alias Kitsulan.Guilds.State

  # guild.v1.Permission: бит N — значение N.
  @bits %{
    administrator: 1,
    view_channel: 2,
    manage_guild: 3,
    manage_channels: 4,
    manage_roles: 5,
    create_invite: 6,
    kick_members: 7,
    ban_members: 8,
    send_messages: 9,
    manage_messages: 10,
    attach_files: 11,
    read_history: 12,
    mention_everyone: 13,
    change_nickname: 14,
    manage_nicknames: 15,
    connect: 16,
    speak: 17,
    mute_members: 18,
    move_members: 19,
    add_reactions: 20,
    pin_messages: 21,
    # Голос (Ш7, Р256).
    video: 22,
    stream: 23,
    use_vad: 24,
    deafen_members: 25,
    # Свои эмодзи и стикеры (Р292).
    manage_expressions: 26,
    # Релизы (Р307): публиковать и снимать с публикации в канале «Релизы».
    publish_files: 27,
    share_torrents: 28,
    manage_webhooks: 29
  }

  @all Enum.reduce(@bits, 0, fn {_name, bit}, acc -> acc ||| 1 <<< bit end)

  # Р36: открытая @everyone, как в Discord; с Ш4в — и реакции (Р75); с Ш7 — голосовая
  # активность, камера и показ экрана (Р256).
  @default_everyone ~w(view_channel read_history send_messages attach_files create_invite
                       change_nickname connect speak add_reactions use_vad video stream)a

  @owner_rank 1_000_000_000

  @type permission :: atom()

  @spec mask([permission()]) :: non_neg_integer()
  def mask(permissions), do: Enum.reduce(permissions, 0, &(&2 ||| bit(&1)))

  @spec all() :: non_neg_integer()
  def all, do: @all

  @spec default_everyone() :: non_neg_integer()
  def default_everyone, do: mask(@default_everyone)

  @spec has?(non_neg_integer(), permission()) :: boolean()
  def has?(mask, permission), do: (mask &&& bit(permission)) != 0

  @doc "Маска оставляет только известные биты."
  @spec known(non_neg_integer()) :: non_neg_integer()
  def known(mask), do: mask &&& @all

  @doc "Права участника на уровне гильдии. Не участник — 0."
  @spec in_guild(State.t(), non_neg_integer()) :: non_neg_integer()
  def in_guild(%State{} = state, user_id) do
    case Map.fetch(state.members, user_id) do
      :error -> 0
      {:ok, member} -> if privileged?(state, member), do: @all, else: base(state, member)
    end
  end

  @doc "Права участника в канале."
  @spec in_channel(State.t(), non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def in_channel(%State{} = state, user_id, channel_id) do
    member = Map.get(state.members, user_id)
    channel = Map.get(state.channels, channel_id)

    cond do
      member == nil or channel == nil ->
        0

      privileged?(state, member) ->
        @all

      true ->
        mask =
          apply_overwrites(
            state,
            base(state, member),
            user_id,
            effective_overwrites(state, channel)
          )

        if (mask &&& bit(:view_channel)) == 0, do: 0, else: mask
    end
  end

  @doc """
  Правила видимости канала: действующие переопределения (свои или категории,
  Р34), урезанные до `view_channel`, в одном порядке. У каналов с равными
  правилами один и тот же круг видящих — на этом стоит общий список
  участников (Р76).
  """
  @spec view_rules(State.t(), map()) :: [map()]
  def view_rules(%State{} = state, channel) do
    view = bit(:view_channel)

    for ow <- effective_overwrites(state, channel),
        ((ow.deny ||| ow.allow) &&& view) != 0 do
      %{
        target: ow.target,
        target_id: ow.target_id,
        deny: ow.deny &&& view,
        allow: ow.allow &&& view
      }
    end
    |> Enum.sort_by(&{&1.target, &1.target_id})
  end

  @doc "Виден ли участнику канал с такими правилами (`view_rules/2`)."
  @spec views?(State.t(), non_neg_integer(), [map()]) :: boolean()
  def views?(%State{} = state, user_id, rules) do
    case Map.fetch(state.members, user_id) do
      :error ->
        false

      {:ok, member} ->
        privileged?(state, member) or
          has?(apply_overwrites(state, base(state, member), user_id, rules), :view_channel)
    end
  end

  # Владелец и роль с `administrator` — все права мимо переопределений.
  defp privileged?(state, member) do
    owner?(state, member.user_id) or (base(state, member) &&& bit(:administrator)) != 0
  end

  @spec owner?(State.t(), non_neg_integer()) :: boolean()
  def owner?(%State{guild: guild}, user_id), do: guild.owner_id == user_id

  @doc "Ранг участника: позиция высшей роли; у владельца — выше любой роли."
  @spec rank(State.t(), non_neg_integer()) :: integer()
  def rank(%State{} = state, user_id) do
    if owner?(state, user_id) do
      @owner_rank
    else
      state.members
      |> Map.get(user_id, %{role_ids: []})
      |> Map.fetch!(:role_ids)
      |> Enum.map(&state.roles[&1].position)
      |> Enum.max(fn -> 0 end)
    end
  end

  @doc "Участник `actor_id` стоит выше участника `target_id`."
  @spec outranks?(State.t(), non_neg_integer(), non_neg_integer()) :: boolean()
  def outranks?(state, actor_id, target_id), do: rank(state, actor_id) > rank(state, target_id)

  @doc "Участник может управлять ролью с этой позицией."
  @spec above_role?(State.t(), non_neg_integer(), integer()) :: boolean()
  def above_role?(state, actor_id, position), do: rank(state, actor_id) > position

  defp base(state, member) do
    Enum.reduce(member.role_ids, State.everyone(state).permissions, fn role_id, acc ->
      acc ||| state.roles[role_id].permissions
    end)
  end

  defp effective_overwrites(_state, %{overwrites: [_ | _] = own}), do: own

  defp effective_overwrites(state, %{parent_id: parent_id}) when is_integer(parent_id) do
    case Map.get(state.channels, parent_id) do
      nil -> []
      parent -> parent.overwrites
    end
  end

  defp effective_overwrites(_state, _channel), do: []

  defp apply_overwrites(state, mask, user_id, overwrites) do
    everyone_id = state.guild.id
    member_role_ids = MapSet.new(state.members[user_id].role_ids)

    {everyone, roles, member} =
      Enum.reduce(overwrites, {nil, {0, 0}, nil}, fn ow, {e, {deny, allow}, m} ->
        cond do
          ow.target == :role and ow.target_id == everyone_id ->
            {ow, {deny, allow}, m}

          ow.target == :role and ow.target_id in member_role_ids ->
            {e, {deny ||| ow.deny, allow ||| ow.allow}, m}

          ow.target == :member and ow.target_id == user_id ->
            {e, {deny, allow}, ow}

          true ->
            {e, {deny, allow}, m}
        end
      end)

    mask
    |> overwrite(everyone && {everyone.deny, everyone.allow})
    |> overwrite(roles)
    |> overwrite(member && {member.deny, member.allow})
  end

  defp overwrite(mask, nil), do: mask
  defp overwrite(mask, {deny, allow}), do: (mask &&& bnot(deny)) ||| allow

  defp bit(permission), do: 1 <<< Map.fetch!(@bits, permission)
end
