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
  4а. Тайм-аут (паритет 2.2, `Kitsulan.Guilds.Timeouts`) снимает права общаться; владельца и
     администратора не касается.
  5. В ветке (Р360) — права её канала, только вместо `send_messages` действует
     `send_messages_in_threads`; приватную ветку видят её участники и модераторы
     веток (`manage_threads`).

  Иерархия: роль сильнее, если её `position` больше. Управлять ролью или
  участником можно, только если своя высшая роль выше; владелец выше всех.
  """

  import Bitwise

  alias Kitsulan.Guilds.{State, TwoFactor}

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
    manage_webhooks: 29,
    # Ветки (Р360).
    manage_threads: 30,
    create_public_threads: 31,
    create_private_threads: 32,
    send_messages_in_threads: 33,
    # Тайм-ауты (паритет 2.2, Р362).
    moderate_members: 34,
    # Журнал действий (паритет 2.1, Р363).
    view_audit_log: 35,
    change_profile: 36,
    use_entrance_sounds: 37,
    request_to_speak: 38,
    manage_stage: 39,
    host_broadcast: 40,
    moderate_broadcast: 41
  }

  @all Enum.reduce(@bits, 0, fn {_name, bit}, acc -> acc ||| 1 <<< bit end)

  # Как право появилось у существующих сообществ (правило Р361):
  #
  # * `:initial` — с первой схемы;
  # * `{:seeded, from, decision}` — закрывает возможность, которая уже была: миграция выдала его там, где
  #   было право `from` (`:everyone` — роли @everyone каждого сообщества);
  # * `{:admin, decision}` — новая возможность: его не выдают, решает администратор сообщества.
  #
  # Паритет с Fluxer по решению владельца — тоже `:seeded` (Р360). Новый бит без записи не пропустит тест.
  @introduced %{
    administrator: :initial,
    view_channel: :initial,
    manage_guild: :initial,
    manage_channels: :initial,
    manage_roles: :initial,
    create_invite: :initial,
    kick_members: :initial,
    ban_members: :initial,
    send_messages: :initial,
    manage_messages: :initial,
    attach_files: :initial,
    read_history: :initial,
    mention_everyone: :initial,
    change_nickname: :initial,
    manage_nicknames: :initial,
    connect: :initial,
    speak: :initial,
    mute_members: :initial,
    move_members: :initial,
    add_reactions: :initial,
    pin_messages: :initial,
    video: {:seeded, :everyone, "Р256"},
    stream: {:seeded, :everyone, "Р256"},
    use_vad: {:seeded, :everyone, "Р256"},
    deafen_members: {:admin, "Р256"},
    manage_expressions: {:admin, "Р292"},
    publish_files: {:admin, "Р307"},
    share_torrents: {:admin, "Р357"},
    manage_webhooks: {:admin, "Р359"},
    manage_threads: {:admin, "Р360"},
    create_public_threads: {:seeded, :send_messages, "Р360"},
    create_private_threads: {:seeded, :send_messages, "Р360"},
    send_messages_in_threads: {:seeded, :send_messages, "Р360"},
    moderate_members: {:admin, "Р362"},
    view_audit_log: {:admin, "Р363"},
    change_profile: {:seeded, :everyone, "Р392"},
    use_entrance_sounds: {:seeded, :everyone, "Р395"},
    request_to_speak: {:seeded, :everyone, "Р421"},
    manage_stage: {:admin, "Р421"},
    host_broadcast: {:admin, "Р422"},
    moderate_broadcast: {:admin, "Р422"}
  }

  @doc """
  Как каждое право появилось у существующих сообществ (правило Р361): `:initial`,
  `{:seeded, from, decision}` или `{:admin, decision}`.
  """
  @spec introduced() :: %{permission() => term()}
  def introduced, do: @introduced

  @doc "Все права по именам — биты `guild.v1.Permission`."
  @spec bits() :: %{permission() => pos_integer()}
  def bits, do: @bits

  # Р36: открытая @everyone, как в Discord; с Ш4в — и реакции (Р75); с Ш7 — голосовая
  # активность, камера и показ экрана (Р256); с Р360 — ветки, как у Fluxer.
  @default_everyone ~w(view_channel read_history send_messages attach_files create_invite
                       change_nickname change_profile connect speak use_entrance_sounds request_to_speak add_reactions use_vad video stream
                       create_public_threads create_private_threads send_messages_in_threads)a

  # Тайм-аут снимает права общаться, как у Fluxer: писать, реакции, файлы, закрепы, ветки (и модерацию
  # веток), публикации, свой ник, голос. Видеть канал и читать историю — можно.
  @timeout_masked ~w(send_messages send_messages_in_threads create_public_threads create_private_threads
                     manage_threads add_reactions attach_files pin_messages mention_everyone change_nickname change_profile
                     connect speak use_entrance_sounds request_to_speak manage_stage host_broadcast moderate_broadcast video stream use_vad publish_files share_torrents)a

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
      :error ->
        0

      {:ok, member} ->
        if privileged?(state, member),
          do: @all,
          else: base(state, member) |> restricted(state, member)
    end
  end

  @doc "Права, которые снимает тайм-аут (паритет 2.2)."
  @spec timeout_masked() :: [permission()]
  def timeout_masked, do: @timeout_masked

  @doc """
  Идёт ли у участника тайм-аут, который действует (паритет 2.2): у владельца и администратора — нет.
  Не участник — нет.
  """
  @spec timed_out?(State.t(), non_neg_integer()) :: boolean()
  def timed_out?(%State{} = state, user_id) do
    case Map.fetch(state.members, user_id) do
      {:ok, member} -> not privileged?(state, member) and timed_out_member?(member)
      :error -> false
    end
  end

  defp timed_out_member?(member), do: Kitsulan.Guilds.Timeouts.live(member) != 0

  defp unless_timed_out(mask, member) do
    if timed_out_member?(member), do: mask &&& bnot(mask(@timeout_masked)), else: mask
  end

  @doc """
  Нет второго фактора там, где сообщество требует его от модераторов (Р364, `Kitsulan.Guilds.TwoFactor`): у
  владельца — всегда есть. Не участник — нет.
  """
  @spec second_factor_missing?(State.t(), non_neg_integer()) :: boolean()
  def second_factor_missing?(%State{} = state, user_id) do
    case Map.fetch(state.members, user_id) do
      {:ok, member} -> second_factor_missing_member?(state, member)
      :error -> false
    end
  end

  @doc "Снято ли право `permission` у участника отсутствием второго фактора (Р364)."
  @spec second_factor_masked?(State.t(), non_neg_integer(), permission()) :: boolean()
  def second_factor_masked?(%State{} = state, user_id, permission),
    do: permission in TwoFactor.masked() and second_factor_missing?(state, user_id)

  defp second_factor_missing_member?(state, member) do
    state.guild.second_factor_required and not member.second_factor and
      not owner?(state, member.user_id)
  end

  defp unless_second_factor_missing(mask, state, member) do
    if second_factor_missing_member?(state, member),
      do: mask &&& bnot(mask(TwoFactor.masked())),
      else: mask
  end

  # Ограничения участника поверх ролей и переопределений: тайм-аут (паритет 2.2) и второй фактор (Р364).
  defp restricted(mask, state, member),
    do: mask |> unless_timed_out(member) |> unless_second_factor_missing(state, member)

  @doc "Права участника в канале или активной ветке (Р360)."
  @spec in_channel(State.t(), non_neg_integer(), non_neg_integer()) :: non_neg_integer()
  def in_channel(%State{} = state, user_id, channel_id) do
    case Map.fetch(state.threads, channel_id) do
      {:ok, thread} -> in_thread(state, user_id, thread)
      :error -> in_plain_channel(state, user_id, channel_id)
    end
  end

  @doc """
  Права участника в ветке (Р360): права её канала, `send_messages` — по `send_messages_in_threads`.
  Приватная ветка не видна тому, кто в ней не участник и не модератор веток.
  """
  @spec in_thread(State.t(), non_neg_integer(), Kitsulan.Threads.Thread.t()) :: non_neg_integer()
  def in_thread(%State{} = state, user_id, thread) do
    parent = in_plain_channel(state, user_id, thread.parent_id)
    send = bit(:send_messages)

    cond do
      parent == 0 ->
        0

      thread.kind == :private and not Kitsulan.Threads.Thread.member?(thread, user_id) and
          not has?(parent, :manage_threads) ->
        0

      has?(parent, :send_messages_in_threads) ->
        parent ||| send

      true ->
        parent &&& bnot(send)
    end
  end

  defp in_plain_channel(%State{} = state, user_id, channel_id) do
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

        if (mask &&& bit(:view_channel)) == 0, do: 0, else: restricted(mask, state, member)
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

  @typedoc """
  Что решило право (Р361): `:owner`, `:administrator`, `:role`, `:no_role`, `:channel_everyone`,
  `:channel_role`, `:channel_member`, `:no_view`, `:timed_out` (паритет 2.2) или `:second_factor_required` (Р364).
  """
  @type source :: atom()

  @type verdict :: %{
          permission: permission(),
          allowed: boolean(),
          source: source(),
          source_id: non_neg_integer(),
          source_channel_id: non_neg_integer()
        }

  @doc """
  Почему у участника есть или нет каждого права (Р361) — в сообществе (`channel_id` — nil) или в канале
  (не ветке). «Есть или нет» — от самой проверки (`in_guild/2`, `in_channel/3`); что решило — разбор тех же
  слоёв в обратном порядке: владелец, администратор, переопределение участника, ролей, @everyone, роли
  участника; в канале без «Видеть канал» остальные права сняты, под тайм-аутом — права общаться, без второго
  фактора, где его требуют от модераторов, — права модерации (Р364). Права — по
  номеру бита. Не участник или
  нет канала — nil.
  """
  @spec explain(State.t(), non_neg_integer(), non_neg_integer() | nil) :: [verdict()] | nil
  def explain(%State{} = state, user_id, channel_id) do
    member = Map.get(state.members, user_id)
    channel = channel_id && Map.get(state.channels, channel_id)

    if member == nil or (channel_id != nil and channel == nil) do
      nil
    else
      mask =
        if channel,
          do: in_plain_channel(state, user_id, channel.id),
          else: in_guild(state, user_id)

      no_view? = channel != nil and not has?(mask, :view_channel)
      timed_out? = timed_out?(state, user_id)
      no_second_factor? = second_factor_missing_member?(state, member)

      for {name, _bit} <- Enum.sort_by(@bits, &elem(&1, 1)) do
        {source, source_id, source_channel_id} =
          cond do
            no_view? and name != :view_channel -> {:no_view, 0, 0}
            timed_out? and name in @timeout_masked -> {:timed_out, 0, 0}
            no_second_factor? and name in TwoFactor.masked() -> {:second_factor_required, 0, 0}
            true -> source(state, member, channel, name)
          end

        %{
          permission: name,
          allowed: has?(mask, name),
          source: source,
          source_id: source_id,
          source_channel_id: source_channel_id
        }
      end
    end
  end

  defp source(state, member, channel, name) do
    cond do
      owner?(state, member.user_id) ->
        {:owner, 0, 0}

      admin = privileged?(state, member) && highest(roles_with(state, member, :administrator)) ->
        {:administrator, admin.id, 0}

      channel == nil ->
        role_source(state, member, name)

      true ->
        channel_source(state, member, channel, name)
    end
  end

  # Решает последний слой, который касается бита: участник, роли (их разрешения сильнее запретов), @everyone;
  # не касается ни один — права ролей.
  defp channel_source(state, member, channel, name) do
    b = bit(name)
    overwrites = effective_overwrites(state, channel)
    from = if channel.overwrites != [], do: channel.id, else: channel.parent_id || 0
    {everyone, roles, own} = member_overwrites(state, member.user_id, overwrites)
    touches? = fn ow -> ow != nil and ((ow.allow ||| ow.deny) &&& b) != 0 end
    allowing = for ow <- roles, (ow.allow &&& b) != 0, do: state.roles[ow.target_id]
    denying = for ow <- roles, (ow.deny &&& b) != 0, do: state.roles[ow.target_id]

    cond do
      touches?.(own) -> {:channel_member, 0, from}
      role = highest(allowing) -> {:channel_role, role.id, from}
      role = highest(denying) -> {:channel_role, role.id, from}
      touches?.(everyone) -> {:channel_everyone, 0, from}
      true -> role_source(state, member, name)
    end
  end

  defp role_source(state, member, name) do
    case highest(roles_with(state, member, name)) do
      nil -> {:no_role, 0, 0}
      role -> {:role, role.id, 0}
    end
  end

  # Роли участника (и @everyone), дающие право.
  defp roles_with(state, member, name) do
    for role <- [State.everyone(state) | Enum.map(member.role_ids, &state.roles[&1])],
        has?(role.permissions, name),
        do: role
  end

  defp highest(roles), do: Enum.max_by(roles, & &1.position, fn -> nil end)

  # Владелец и роль с `administrator` — все права мимо переопределений.
  # Администратор без второго фактора там, где его требуют (Р364), — не администратор.
  defp privileged?(state, member) do
    owner?(state, member.user_id) or
      ((base(state, member) &&& bit(:administrator)) != 0 and
         not second_factor_missing_member?(state, member))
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

  @doc "Посетителю доступны лишь просмотр и история по @everyone, без обхода администратором."
  def visitor?(state, channel) do
    rights = everyone_in_channel(state, channel)
    has?(rights, :view_channel) and has?(rights, :read_history)
  end

  @doc "Права @everyone с учётом переопределений канала или родительской категории."
  def everyone_in_channel(state, channel) do
    rule =
      Enum.find(
        effective_overwrites(state, channel),
        &(&1.target == :role and &1.target_id == state.guild.id)
      )

    overwrite(State.everyone(state).permissions, rule && {rule.deny, rule.allow})
  end

  # Бот не участник. Его роль после @everyone, включая наследование категории.
  def bot_in_channel(state, channel, role) do
    rules = effective_overwrites(state, channel)

    Enum.reduce(
      [State.everyone(state), role],
      State.everyone(state).permissions ||| role.permissions,
      fn target, mask ->
        ow = Enum.find(rules, &(&1.target == :role and &1.target_id == target.id))
        overwrite(mask, ow && {ow.deny, ow.allow})
      end
    )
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
    {everyone, roles, member} = member_overwrites(state, user_id, overwrites)

    roles =
      Enum.reduce(roles, {0, 0}, fn ow, {deny, allow} ->
        {deny ||| ow.deny, allow ||| ow.allow}
      end)

    mask
    |> overwrite(everyone && {everyone.deny, everyone.allow})
    |> overwrite(roles)
    |> overwrite(member && {member.deny, member.allow})
  end

  # Переопределения, которые касаются участника: @everyone, его ролей, его самого.
  defp member_overwrites(state, user_id, overwrites) do
    everyone_id = state.guild.id
    member_role_ids = MapSet.new(state.members[user_id].role_ids)

    Enum.reduce(overwrites, {nil, [], nil}, fn ow, {e, roles, m} ->
      cond do
        ow.target == :role and ow.target_id == everyone_id -> {ow, roles, m}
        ow.target == :role and ow.target_id in member_role_ids -> {e, [ow | roles], m}
        ow.target == :member and ow.target_id == user_id -> {e, roles, ow}
        true -> {e, roles, m}
      end
    end)
  end

  defp overwrite(mask, nil), do: mask
  defp overwrite(mask, {deny, allow}), do: (mask &&& bnot(deny)) ||| allow

  defp bit(permission), do: 1 <<< Map.fetch!(@bits, permission)
end
