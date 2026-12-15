defmodule Kitsulan.Guilds do
  @moduledoc """
  Гильдии (контракт — guild.v1). Создание новой гильдии — здесь; всё, что
  меняет существующую, идёт через её процесс (`Kitsulan.Guilds.Server`), а
  сами команды — в `Kitsulan.Guilds.Commands`.

  `actor` во всех функциях — id пользователя, который выполняет команду.
  """

  import Ecto.Query

  alias Kitsulan.{Account, Error, Repo, Snowflake}

  alias Kitsulan.Guilds.{
    Channel,
    ChannelNames,
    Commands,
    Emojis,
    Expressions,
    Guild,
    Images,
    Invite,
    Member,
    MemberProfile,
    Permissions,
    Server,
    Stickers,
    Template
  }

  alias Kitsulan.Files.ImageFields
  alias Kitsulan.Messages.Stream

  @max_guilds_per_user 100
  # Значок роли (Р292): картинка без размеров, до 256 КиБ, без анимации — как у Fluxer.
  @role_icon [icon_blake3: nil]
  @role_icon_bytes 256 * 1024
  @max_initial_channels 50

  @doc """
  Новая гильдия: @everyone (Р36), владелец — участник, начальные каналы от
  клиента (Р33); без них — один текстовый «general». Значок — ссылка на
  картинку в `kitsulan:instance` (Р282), как при смене.
  """
  @spec create_guild(non_neg_integer(), map()) :: {:ok, Guild.t()} | {:error, Error.t()}
  def create_guild(owner_id, attrs) do
    with {:ok, name} <- Commands.check_name(attrs.name, "name", 100),
         :ok <- guild_count_ok(owner_id),
         {:ok, plan} <- creation_plan(attrs),
         {:ok, _refs, _attrs} <- Images.ref(%{icon_blake3: attrs.icon_blake3}) do
      icon = if attrs.icon_blake3 in [nil, ""], do: nil, else: attrs.icon_blake3
      guild_id = Snowflake.next_id()
      now = DateTime.utc_now()

      Repo.transaction(fn ->
        guild =
          %Guild{id: guild_id, name: name, icon_blake3: icon, owner_id: owner_id}
          |> struct!(plan.settings)
          |> Repo.insert!()

        role_ids = Template.insert_roles(guild_id, plan)

        # Участие владельца — строка потока его аккаунта (Р87).
        version = Kitsulan.Settings.join_version!(owner_id, guild_id)

        Repo.insert!(%Member{
          guild_id: guild_id,
          user_id: owner_id,
          joined_at: now,
          join_source: :creator,
          joined_id: Snowflake.fence(),
          version: version
        })

        ids = insert_channels(guild_id, plan.channels, role_ids)

        guild =
          guild
          |> Ecto.Changeset.change(
            system_channel_id: ids[plan.system_channel],
            afk_channel_id: ids[plan.afk_channel]
          )
          |> Repo.update!()

        {guild, version}
      end)
      |> case do
        {:ok, {guild, version}} ->
          # Сессии владельца на новое сообщество не подписаны: как при вступлении,
          # они подпишутся и пришлют `GuildCreated`; следом — версия аккаунта.
          Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{owner_id}", {:joined_guild, guild.id})
          Account.announce(owner_id, version)
          {:ok, guild}
      end
    end
  end

  # --- Команды существующей гильдии ---

  @doc """
  Изменить сообщество. Новые картинки — значок, баннер, заставка, фон карточки (Р282, Р289,
  `Kitsulan.Guilds.Images`) — ссылки до процесса сообщества: запрос в Kitsunebi не задерживает его
  команды. Команда не прошла — ссылки снимаются; прошла — заменённые картинки отпускает она сама, в
  той же транзакции.
  """
  def update_guild(guild_id, actor, attrs) do
    with {:ok, refs, attrs} <- Images.ref(attrs) do
      case run_structure(guild_id, {Commands, :update_guild, [actor, attrs]}) do
        {:ok, guild} ->
          {:ok, guild}

        {:error, _} = error ->
          Images.release(refs)
          error
      end
    end
  end

  @doc """
  Можно ли грузить значок сообщества (Р282) — до загрузки, чтобы не грузить зря: в сообществе нужно
  право `manage_guild`; `0` — значок нового сообщества, человек ещё не упёрся в предел сообществ.
  Окончательно право проверяет `update_guild/3`.
  """
  @spec may_set_icon(non_neg_integer(), non_neg_integer()) :: :ok | {:error, Error.t()}
  def may_set_icon(0, actor), do: guild_count_ok(actor)

  def may_set_icon(guild_id, actor) do
    with {:ok, :ok} <- run(guild_id, {Commands, :may_manage, [actor]}), do: :ok
  end

  @doc """
  Заменить лобби (Ш5.4в2, Р169): `{:ok, {:updated, версия, страница}}` или
  `{:ok, {:conflict, версия, страница}}`, если лобби правили после
  `expected_version`. Лобби — своя версия рядом со структурой: версию
  структуры правка не двигает.
  """
  def update_lobby(guild_id, actor, expected_version, page, own_host),
    do: run(guild_id, {Commands, :update_lobby, [actor, expected_version, page, own_host]})

  def list_incoming_webhooks(guild_id, actor),
    do: run(guild_id, {Commands, :list_incoming_webhooks, [actor]})

  def delete_guild(guild_id, actor), do: run(guild_id, {Commands, :delete_guild, [actor]})

  @doc "Передать владение (Р78): пароль владельца — до процесса гильдии, Argon2 его не держит."
  def transfer_ownership(guild_id, actor, user_id, password) do
    with {:ok, _credential} <- Kitsulan.Identity.verify_password(actor, password, "password"),
         do: run_structure(guild_id, {Commands, :transfer_ownership, [actor, user_id]})
  end

  @doc """
  Требование второго фактора от модераторов (Р364): подтверждение владельца паролем или ключом — до процесса
  гильдии, Argon2 его не держит.
  """
  def set_second_factor_required(guild_id, actor, required, proof) do
    with :ok <- Kitsulan.Identity.confirm(actor, proof),
         do: run_structure(guild_id, {Commands, :set_second_factor_required, [actor, required]})
  end

  @doc """
  Второй фактор человека появился или пропал (`Kitsulan.Identity.announce_security/1`) — его сообществам:
  где второй фактор требуется от модераторов, меняются его права (`Kitsulan.Guilds.TwoFactor`).
  """
  @spec second_factor_changed(non_neg_integer()) :: :ok
  def second_factor_changed(user_id) do
    present = Kitsulan.Guilds.TwoFactor.has?(user_id)

    for guild_id <- member_guild_ids(user_id),
        do: run(guild_id, {Commands, :second_factor_changed, [user_id, present]})

    :ok
  end

  def create_channel(guild_id, actor, attrs),
    do: run_structure(guild_id, {Commands, :create_channel, [actor, attrs]})

  def update_channel(guild_id, actor, channel_id, attrs),
    do: run_structure(guild_id, {Commands, :update_channel, [actor, channel_id, attrs]})

  def delete_channel(guild_id, actor, channel_id),
    do: run_structure(guild_id, {Commands, :delete_channel, [actor, channel_id]})

  def set_overwrite(guild_id, actor, channel_id, overwrite),
    do: run_structure(guild_id, {Commands, :set_overwrite, [actor, channel_id, overwrite]})

  def delete_overwrite(guild_id, actor, channel_id, target, target_id),
    do:
      run_structure(
        guild_id,
        {Commands, :delete_overwrite, [actor, channel_id, target, target_id]}
      )

  def replace_overwrites(guild_id, actor, channel_id, overwrites),
    do: run_structure(guild_id, {Commands, :replace_overwrites, [actor, channel_id, overwrites]})

  def reorder_channels(guild_id, actor, placements),
    do: run_structure(guild_id, {Commands, :reorder_channels, [actor, placements]})

  def set_role_hoist_positions(guild_id, actor, positions),
    do: run_structure(guild_id, {Commands, :set_role_hoist_positions, [actor, positions]})

  def reorder_roles(guild_id, actor, role_ids),
    do: run_structure(guild_id, {Commands, :reorder_roles, [actor, role_ids]})

  def create_role(guild_id, actor, attrs),
    do: run_structure(guild_id, {Commands, :create_role, [actor, attrs]})

  @doc """
  Правка роли. Значок-картинка (Р292): ссылка — до процесса сообщества, не больше 256 КиБ и без
  анимации; правка не прошла — ссылка снята.
  """
  def update_role(guild_id, actor, role_id, attrs) do
    with {:ok, refs, attrs} <-
           ImageFields.ref(@role_icon, attrs, max_bytes: @role_icon_bytes, static: true) do
      case run_structure(guild_id, {Commands, :update_role, [actor, role_id, attrs]}) do
        {:ok, _role} = ok ->
          ok

        {:error, _} = error ->
          ImageFields.release(refs)
          error
      end
    end
  end

  @doc "Паспорт загрузки значка роли — только с правом `manage_roles` (Р292)."
  def may_set_role_icon(guild_id, actor) do
    with {:ok, :ok} <- run(guild_id, {Commands, :may_manage_roles, [actor]}), do: :ok
  end

  @doc "Предел значка роли."
  def role_icon_bytes, do: @role_icon_bytes

  def delete_role(guild_id, actor, role_id),
    do: run_structure(guild_id, {Commands, :delete_role, [actor, role_id]})

  @doc """
  Добавить свои эмодзи (Р292): `{:ok, добавленные, отказы}` — отказ у своего эмодзи, остальные
  добавлены. Ссылки на картинки — до процесса сообщества; команда не прошла — сняты.
  """
  def create_emojis(guild_id, actor, items) do
    if length(items) > Emojis.max_batch() do
      {:error, Error.invalid("emojis", "не больше #{Emojis.max_batch()} эмодзи за раз")}
    else
      {ready, failed} = Emojis.ref(items)

      case run_structure(guild_id, {Emojis, :create, [actor, ready]}) do
        {:ok, {created, refused}} ->
          {:ok, created, failed ++ refused}

        {:error, _} = error ->
          Images.release(Enum.map(ready, & &1.blake3))
          error
      end
    end
  end

  @doc "Копия получает свою ссылку на тот же файл. Вызов Kitsunebi — до транзакции структуры."
  def clone_expression(guild_id, actor, {kind, _} = expression) do
    with :ok <- may_upload_expression(guild_id, actor),
         {:ok, source} <- Expressions.clone_source(expression, guild_id),
         :ok <- Expressions.limit_clones(guild_id),
         {:ok, _} <- Expressions.ref_image(source.blake3) do
      module = if kind == :emoji_id, do: Emojis, else: Stickers
      command = {module, :create, [actor, {:clone, expression}]}

      case run_structure(guild_id, command) do
        {:ok, {[emoji], []}} ->
          {:ok, emoji}

        {:ok, {[], [{_, error}]}} ->
          {:error, error}

        {:ok, sticker} ->
          {:ok, sticker}

        {:error, _} = error ->
          Images.release([source.blake3])
          error
      end
    end
  end

  def list_emojis(guild_id, actor), do: run(guild_id, {Emojis, :list_for, [actor]})

  def update_emoji(guild_id, actor, emoji_id, name),
    do: run_structure(guild_id, {Emojis, :update, [actor, emoji_id, name]})

  def delete_emoji(guild_id, actor, emoji_id),
    do: run_structure(guild_id, {Emojis, :delete, [actor, emoji_id]})

  @doc "Паспорт загрузки эмодзи или стикера — только с правом `manage_expressions` (Р292)."
  def may_upload_expression(guild_id, actor) do
    with {:ok, :ok} <- run(guild_id, {Emojis, :may_upload, [actor]}), do: :ok
  end

  def list_stickers(guild_id, actor), do: run(guild_id, {Stickers, :list_for, [actor]})

  @doc "Добавить стикер (Р292): ссылка на картинку — до процесса сообщества; не прошёл — снята."
  def create_sticker(guild_id, actor, attrs) do
    with {:ok, ready} <- Stickers.ref(attrs) do
      case run_structure(guild_id, {Stickers, :create, [actor, ready]}) do
        {:ok, sticker} ->
          {:ok, sticker}

        {:error, _} = error ->
          Images.release([ready.blake3])
          error
      end
    end
  end

  def update_sticker(guild_id, actor, sticker_id, attrs),
    do: run_structure(guild_id, {Stickers, :update, [actor, sticker_id, attrs]})

  def delete_sticker(guild_id, actor, sticker_id),
    do: run_structure(guild_id, {Stickers, :delete, [actor, sticker_id]})

  # До сетевого обращения к Kitsunebi проверяем право, а при записи проверяем снова.
  def update_member(guild_id, actor, user_id, %{profile: patch} = attrs) when is_map(patch) do
    with {:ok, :ok} <- run(guild_id, {Commands, :may_change_profile, [actor, user_id]}),
         {:ok, refs, _} <- MemberProfile.ref(patch) do
      case run(guild_id, {Commands, :update_member, [actor, user_id, attrs]}) do
        {:ok, _} = result ->
          result

        {:error, _} = error ->
          ImageFields.release(refs)
          error
      end
    end
  end

  def update_member(guild_id, actor, user_id, attrs),
    do: run(guild_id, {Commands, :update_member, [actor, user_id, attrs]})

  @doc """
  Перенести участника в другой голосовой канал или отключить (Ш7, Р259): одно его подключение или
  все (`connection_id` 0, Р369).
  """
  def move_voice_member(guild_id, actor, user_id, channel_id, connection_id \\ 0)

  # Без номера — команда прежней арности: её понимает и узел до Р369 (Р354).
  def move_voice_member(guild_id, actor, user_id, channel_id, 0),
    do: run(guild_id, {Kitsulan.Guilds.Voice, :move, [actor, user_id, channel_id]})

  def move_voice_member(guild_id, actor, user_id, channel_id, connection_id),
    do:
      run(
        guild_id,
        {Kitsulan.Guilds.Voice, :move, [actor, user_id, channel_id, connection_id]}
      )

  def kick_member(guild_id, actor, user_id, reason \\ "") do
    with {:ok, _} = result <- run(guild_id, {Commands, :kick_member, [actor, user_id, reason]}) do
      drop_heir(guild_id, user_id)
      result
    end
  end

  @doc "Бан; `opts` — `duration_s` и `delete_message_s` (паритет 2.2, `Commands.ban_member/5`)."
  def ban_member(guild_id, actor, user_id, reason, opts \\ %{}) do
    with {:ok, _} = result <-
           run(guild_id, {Commands, :ban_member, [actor, user_id, reason, opts]}) do
      drop_heir(guild_id, user_id)
      result
    end
  end

  def unban_member(guild_id, actor, user_id),
    do: run(guild_id, {Commands, :unban_member, [actor, user_id]})

  def list_bans(guild_id, actor), do: run(guild_id, {Commands, :list_bans, [actor]})

  @doc "Журнал действий сообщества (паритет 2.1, Р363): `Kitsulan.Guilds.AuditLog.list/3`."
  def list_audit_log(guild_id, actor, params),
    do: run(guild_id, {Kitsulan.Guilds.AuditLog, :list, [actor, params]})

  @doc "Почему у участника есть или нет прав (Р361): `Kitsulan.Guilds.Permissions.explain/3`."
  def explain_permissions(guild_id, actor, channel_id, user_id),
    do: run(guild_id, {Commands, :explain_permissions, [actor, channel_id, user_id]})

  @doc """
  Поиск участников для страницы участников (Р76). Права проверяет процесс
  гильдии, саму выборку — вызывающий процесс по базе
  (`Kitsulan.Guilds.Members.page/3`).
  """
  def search_members(guild_id, actor, params) do
    with {:ok, visibility} <- run(guild_id, {Commands, :check_member_search, [actor]}) do
      # Запретить и отбор, иначе источник можно узнать по числу совпадений.
      if visibility != :with_sources and (params.join_sources != [] or params.invite_codes != []) do
        {:error,
         Error.new(:permission_denied, "для отбора по источнику нужно право manage_guild")}
      else
        {:ok, Kitsulan.Guilds.Members.page(guild_id, params, visibility)}
      end
    end
  end

  def create_invite(guild_id, actor, channel_id, expires_in_s, max_uses, temporary \\ false),
    do:
      run(
        guild_id,
        {Commands, :create_invite, [actor, channel_id, expires_in_s, max_uses, temporary]}
      )

  def list_invites(guild_id, actor, channel_id),
    do: run(guild_id, {Commands, :list_invites, [actor, channel_id]})

  @doc "Свой адрес сообщества (Р364): `%{code, uses}`; `manage_guild`."
  def vanity(guild_id, actor), do: run(guild_id, {Commands, :vanity, [actor]})

  @doc "Задать (`code`) или убрать (пусто) свой адрес сообщества; `manage_guild`."
  def set_vanity(guild_id, actor, code),
    do: run_structure(guild_id, {Commands, :set_vanity, [actor, code]})

  def leave_guild(guild_id, actor, issued_at_ms, delete_messages \\ false) do
    with {:ok, true} = result <-
           run(guild_id, {Commands, :leave_guild, [actor, issued_at_ms, delete_messages]}) do
      if delete_messages, do: Kitsulan.Messages.Purges.kick()
      drop_heir(guild_id, actor)
      result
    end
  end

  # --- Наследники (Р288) ---

  @doc "Очередь наследников и срок отсутствия (`Commands.set_heirs/4`)."
  def set_heirs(guild_id, actor, heir_ids, days),
    do: run_structure(guild_id, {Commands, :set_heirs, [actor, heir_ids, days]})

  @doc "Отказаться быть наследником; не наследник — успех."
  def decline_heir(guild_id, actor),
    do: run_structure(guild_id, {Commands, :drop_heir, [actor]})

  @doc "Передать владение наследнику по поводу (`Kitsulan.Guilds.Heirs`): новый владелец или `nil`."
  @spec inherit(non_neg_integer(), Kitsulan.Guilds.Heirs.reason()) ::
          {:ok, non_neg_integer() | nil} | {:error, Error.t()}
  def inherit(guild_id, reason), do: run_structure(guild_id, {Commands, :inherit, [reason]})

  # Ушедший из сообщества уходит и из очереди наследников — изменением структуры.
  defp drop_heir(guild_id, user_id),
    do: run_structure(guild_id, {Commands, :drop_heir, [user_id]})

  # --- По коду инвайта ---

  @doc "Гильдия инвайта; `nil` — такого инвайта гильдии нет."
  @spec invite_guild_id(String.t()) :: non_neg_integer() | nil
  def invite_guild_id(code) when is_binary(code) and code != "" do
    Repo.one(from i in Invite.by_code(code), select: i.guild_id)
  end

  def invite_guild_id(_code), do: nil

  # Команды по коду инвайта — данными (Р343): так их видит и журнал действий (Р363).
  def get_invite(code), do: by_invite(code, {Commands, :preview, [code]})
  def join_by_invite(actor, code), do: by_invite(code, {Commands, :join_by_invite, [actor, code]})

  def revoke_invite(actor, code) do
    with id when is_integer(id) <- invite_guild_id(code),
         {:ok, _} = result <- run(id, {Commands, :revoke_invite, [actor, code]}) do
      Kitsulan.Guilds.Visit.notify(id)
      result
    else
      nil -> {:error, Error.new(:not_found, "инвайт недействителен")}
      error -> error
    end
  end

  @doc "Регистрация по инвайту гильдии (Р28); `account_multi` — из `Kitsulan.Registration`."
  def register_with_invite(code, account_multi),
    do: by_invite(code, &Commands.register_with_invite(&1, code, account_multi))

  # --- С главной инстанса (Ш5.4а) ---

  def join_from_home(guild_id, actor), do: run(guild_id, {Commands, :join_from_home, [actor]})
  def home_card(guild_id, actor), do: run(guild_id, {Commands, :home_card, [actor]})

  @doc "Гильдии, в которых пользователь — участник (для `Ready`)."
  @spec member_guild_ids(non_neg_integer()) :: [non_neg_integer()]
  def member_guild_ids(user_id) do
    Repo.all(from m in Member.of_user(user_id), select: m.guild_id, order_by: m.guild_id)
  end

  @doc "Состояние гильдии — для тестов."
  def state(guild_id), do: run(guild_id, {__MODULE__, :state_command, []})

  @doc false
  def state_command(state), do: {:ok, state, state, []}

  # --- Внутреннее ---

  defp run(guild_id, command), do: Server.run(guild_id, command)

  # Команда структуры: сообщество, каналы, роли, права каналов (Р86).
  defp run_structure(guild_id, command), do: Server.run_structure(guild_id, command)

  defp by_invite(code, command) do
    case invite_guild_id(code) do
      nil -> {:error, Error.new(:not_found, "инвайт недействителен или исчерпан")}
      guild_id -> run(guild_id, command)
    end
  end

  defp guild_count_ok(user_id) do
    if Repo.aggregate(Member.of_user(user_id), :count) <
         @max_guilds_per_user,
       do: :ok,
       else:
         {:error,
          Error.new(:limit_exceeded, "предел гильдий у пользователя: #{@max_guilds_per_user}",
            reason: :guild_limit,
            params: %{max: @max_guilds_per_user}
          )}
  end

  defp creation_plan(%{template: t, initial_channels: []}) when not is_nil(t),
    do: Template.plan(t)

  defp creation_plan(%{template: t}) when not is_nil(t),
    do: {:error, Error.invalid("template", "нельзя одновременно передать initial_channels")}

  defp creation_plan(%{initial_channels: initial}) do
    initial = if initial == [], do: [%{kind: :text, name: "general", parent: 0}], else: initial

    with {:ok, channels} <- plan_channels(initial) do
      system = Enum.find(channels, &(&1.kind in [:text, :news]))

      {:ok,
       %{
         channels: channels,
         roles: [],
         settings: %{},
         everyone_permissions: Permissions.default_everyone(),
         system_channel: system && system.index,
         afk_channel: nil
       }}
    end
  end

  # Проверка начальных каналов: родитель — категория раньше по списку.
  defp plan_channels(initial) when length(initial) > @max_initial_channels,
    do: {:error, Error.invalid("initial_channels", "не больше #{@max_initial_channels} каналов")}

  defp plan_channels(initial) do
    initial
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {channel, index}, {:ok, planned} ->
      field = "initial_channels[#{index - 1}]"

      with {:ok, name} <- Commands.check_name(channel.name, field <> ".name", 100),
           :ok <- check_initial_kind(channel.kind, field),
           {:ok, url} <- Channel.link_url(channel.kind, channel[:url], field <> ".url"),
           :ok <- check_initial_parent(channel, planned, field) do
        # Новое сообщество — без «гибких имён» (Р364).
        name = ChannelNames.fit(%Guild{}, channel.kind, name)

        {:cont,
         {:ok,
          planned ++
            [%{kind: channel.kind, url: url, name: name, parent: channel.parent, index: index}]}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp check_initial_kind(kind, _field)
       when kind in [
              :text,
              :voice,
              :category,
              :releases,
              :news,
              :forum,
              :media,
              :link,
              :stage,
              :broadcast
            ],
       do: :ok

  defp check_initial_kind(_kind, field),
    do: {:error, Error.invalid(field <> ".kind", "неизвестный вид канала")}

  defp check_initial_parent(%{parent: 0}, _planned, _field), do: :ok

  defp check_initial_parent(%{kind: :category}, _planned, field),
    do: {:error, Error.invalid(field <> ".parent", "категория не может лежать в категории")}

  defp check_initial_parent(%{parent: parent}, planned, field) do
    case Enum.find(planned, &(&1.index == parent)) do
      %{kind: :category} -> :ok
      _ -> {:error, Error.invalid(field <> ".parent", "родитель — категория раньше по списку")}
    end
  end

  # Позиция — порядок среди соседей с тем же родителем, как в списке клиента.
  defp insert_channels(guild_id, channels, roles) do
    ids = Map.new(channels, &{&1.index, Snowflake.next_id()})

    {rows, _} =
      Enum.map_reduce(channels, %{}, fn c, siblings ->
        position = Map.get(siblings, c.parent, 0)

        row =
          %Channel{
            id: ids[c.index],
            guild_id: guild_id,
            parent_id: ids[c.parent],
            kind: c.kind,
            url: c[:url],
            forum: Map.get(c, :forum, Kitsulan.Guilds.Forum.default(c.kind)),
            name: c.name,
            position: position
          }
          |> struct!(
            Map.take(c, [
              :topic,
              :nsfw,
              :slowmode_ms,
              :bitrate,
              :user_limit,
              :default_auto_archive_minutes,
              :default_thread_slowmode_ms
            ])
          )

        {{row, Map.get(c, :overwrites, [])}, Map.put(siblings, c.parent, position + 1)}
      end)

    # Сначала корень, чтобы ссылка на категорию работала при любом порядке в шаблоне.
    rows
    |> Enum.sort_by(fn {row, _} -> not is_nil(row.parent_id) end)
    |> Enum.each(fn {row, overwrites} ->
      Stream.insert!(row.id, :guild)
      Repo.insert!(row)
      Template.insert_overwrites(row.id, overwrites, roles)
    end)

    ids
  end
end
