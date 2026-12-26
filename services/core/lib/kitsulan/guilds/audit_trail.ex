defmodule Kitsulan.Guilds.AuditTrail do
  @moduledoc """
  Журнал действий сообщества как проекция результатов команд (паритет 2.1, Р363): записи строятся в одном месте
  из команды (`{модуль, функция, аргументы}`, Р343), состояния сообщества до и после, событий и ответа — а не
  вызовами в каждой команде.

  Процесс сообщества исполняет команду с записью и саму запись в одной транзакции (Р149): до команды проекция
  снимает из базы то, чего нет в состоянии (`capture/2`: строка инвайта перед отзывом, авторы удаляемых
  сообщений, ветка в архиве), после — пишет записи (`record!/6`).

  `@commands` — все команды модулей команд: проекция или `:none` (не пишется: чтение, своё, по сроку). Тест
  сверяет её с функциями модулей — новая команда без решения не пройдёт.

  Поля «было → стало» — как в контракте: маски прав ядра, вид канала именем, id (0 — нет), картинки — hex
  BLAKE3, время — мс. У записи — имя цели на момент действия (представление данных); имён людей нет (Р149).
  """

  alias Kitsulan.Repo
  alias Kitsulan.Guilds.{AuditLog, Commands, Emojis, Server, Stickers, Voice}
  alias Kitsulan.Messages.Commands, as: MessageCommands
  alias Kitsulan.News.Commands, as: NewsCommands
  alias Kitsulan.Threads.Commands, as: ThreadCommands

  @commands %{
    # Сообщество
    {Commands, :authorize_swarm_revoke} => :none,
    {Commands, :update_guild} => :guild_update,
    {Commands, :transfer_ownership} => :guild_update,
    {Commands, :set_heirs} => :guild_update,
    {Commands, :update_lobby} => :lobby_update,
    {Commands, :inherit} => :inherit,
    {Commands, :delete_guild} => :none,
    {Commands, :drop_heir} => :none,
    # Каналы и права каналов
    {Commands, :create_channel} => :channel_create,
    {Commands, :update_channel} => :channel_update,
    {Commands, :delete_channel} => :channel_delete,
    {Commands, :reorder_channels} => :none,
    {Commands, :set_overwrite} => :overwrites,
    {Commands, :delete_overwrite} => :overwrites,
    {Commands, :replace_overwrites} => :overwrites,
    # Роли
    {Commands, :put_bot_role} => :bot_role,
    {Commands, :remove_bot_role} => :bot_role,
    {Kitsulan.Bots, :cleanup_role} => :retired_role,
    {Commands, :create_role} => :role_create,
    {Commands, :update_role} => :role_update,
    {Commands, :delete_role} => :role_delete,
    {Commands, :reorder_roles} => :role_positions,
    {Commands, :set_role_hoist_positions} => :role_positions,
    # Участники
    {Commands, :update_member} => :member_update,
    {Commands, :kick_member} => :member_kick,
    {Commands, :ban_member} => :member_ban,
    {Commands, :unban_member} => :member_unban,
    {Commands, :leave_guild} => :none,
    {Commands, :remove_temporary} => :none,
    {Commands, :expire_ban} => :none,
    {Commands, :expire_timeout} => :none,
    {Voice, :move} => :voice_move,
    # Инвайты и вступление
    {Commands, :create_invite} => :invite_create,
    {Commands, :revoke_invite} => :invite_delete,
    {Commands, :join_by_invite} => :none,
    {Commands, :vanity} => :none,
    {Commands, :set_vanity} => :guild_update,
    {Commands, :set_second_factor_required} => :guild_update,
    {Commands, :second_factor_changed} => :none,
    {Commands, :join_from_home} => :none,
    {Commands, :join_from_directory} => :none,
    {Commands, :register_with_invite} => :none,
    # Чтение и проверки
    {Commands, :check_member_search} => :none,
    {Commands, :explain_permissions} => :none,
    {Commands, :home_card} => :none,
    {Commands, :list_bans} => :none,
    {Commands, :list_invites} => :none,
    {Commands, :may_manage} => :none,
    {Commands, :may_manage_roles} => :none,
    {Commands, :may_change_profile} => :none,
    {Commands, :preview} => :none,
    {AuditLog, :list} => :none,
    # Эмодзи и стикеры
    {Emojis, :create} => :emoji_create,
    {Emojis, :update} => :emoji_update,
    {Emojis, :delete} => :emoji_delete,
    {Stickers, :create} => :sticker_create,
    {Stickers, :update} => :sticker_update,
    {Stickers, :delete} => :sticker_delete,
    # Подписки на новостные каналы (Р359)
    {Commands, :list_incoming_webhooks} => :none,
    {Kitsulan.Webhooks, :change} => :webhook,
    {Kitsulan.Webhooks, :deliver} => :none,
    {NewsCommands, :follow} => :follow_create,
    {NewsCommands, :unfollow} => :follow_delete,
    {NewsCommands, :publish} => :none,
    {NewsCommands, :deliver} => :none,
    {NewsCommands, :sync} => :none,
    {NewsCommands, :source} => :none,
    # Сообщения: своё и чтение — нет; чужое удалил модератор, массово, при бане, закрепы — да
    {MessageCommands, :delete_own} => :none,
    {MessageCommands, :clear} => :messages_clear,
    {MessageCommands, :delete} => :messages_delete,
    {MessageCommands, :purge_author} => :messages_purge,
    {MessageCommands, :pin} => :message_pin,
    {MessageCommands, :unpin} => :message_unpin,
    {MessageCommands, :send} => :none,
    # Р422. Цитата видна в постоянной истории от имени модератора, как обычная отправка.
    {MessageCommands, :keep_broadcast_line} => :none,
    {MessageCommands, :bot_send} => :none,
    {MessageCommands, :bot_edit} => :none,
    {MessageCommands, :edit} => :none,
    {MessageCommands, :add_reaction} => :none,
    {MessageCommands, :remove_reaction} => :none,
    {MessageCommands, :clear_reactions} => :none,
    {MessageCommands, :apply_embeds} => :none,
    {MessageCommands, :suppress_embeds} => :none,
    {MessageCommands, :edit_attachment} => :none,
    {MessageCommands, :delete_attachment} => :none,
    {MessageCommands, :pin_attachment} => :none,
    {MessageCommands, :publish_release} => :none,
    {MessageCommands, :withdraw_release} => :none,
    # Удалил администратор инстанса по жалобе (Р365) — в журнал инстанса, не сообщества.
    {MessageCommands, :admin_delete} => :none,
    # Ветки
    {ThreadCommands, :create} => :thread_create,
    {ThreadCommands, :update} => :thread_update,
    {ThreadCommands, :delete} => :thread_delete,
    {ThreadCommands, :admin_delete} => :none,
    {ThreadCommands, :auto_archive} => :none,
    {ThreadCommands, :join} => :none,
    {ThreadCommands, :leave} => :none,
    {ThreadCommands, :add_member} => :none,
    {ThreadCommands, :remove_member} => :none,
    {ThreadCommands, :update_member_settings} => :none,
    {ThreadCommands, :get} => :none,
    {ThreadCommands, :list_archived} => :none,
    {ThreadCommands, :forum_unreads} => :none,
    {ThreadCommands, :search} => :none
  }

  @guild_fields ~w(name description icon_blake3 banner_blake3 detached_banner splash_blake3 splash_card_alignment
                   embed_splash_blake3 default_notification_level invites_paused visits_enabled message_history_cutoff_ms explicit_content_filter join_from_home owner_id heir_ids
                   inherit_after_days system_channel_id suppress_join_notices afk_channel_id afk_timeout_s
                   hide_owner_crown flexible_channel_names verification_level nsfw
                   content_warning content_warning_text member_dms_disabled vanity_code allow_emoji_cloning allow_sticker_cloning
                   second_factor_required)a
  @channel_fields ~w(name kind parent_id position topic url nsfw slowmode_ms user_limit bitrate e2ee public_archive
                     voice_node_id default_auto_archive_minutes default_thread_slowmode_ms content_warning
                     content_warning_text voice_connection_limit forum)a
  @role_fields ~w(name color position permissions hoist hoist_position mentionable icon_blake3 unicode_emoji)a
  @member_fields ~w(nickname voice_mute voice_deaf timeout_until_ms)a
  @emoji_fields ~w(name animated creator_id)a
  @sticker_fields ~w(name description tags animated creator_id)a
  @thread_fields ~w(name archived locked invitable auto_archive_minutes slowmode_ms applied_tags pinned)a

  @doc "Все команды и их проекции — для теста полноты."
  @spec commands() :: %{{module(), atom()} => atom()}
  def commands, do: @commands

  @doc "Пишет ли команда журнал: тогда процесс сообщества исполняет её в транзакции с записью."
  @spec journaled?(Kitsulan.Command.t()) :: boolean()
  def journaled?(command) do
    case unwrap(command) do
      {module, fun, _args} -> Map.get(@commands, {module, fun}, :none) != :none
      _fun -> false
    end
  end

  @doc "До команды, в её транзакции: то, чего после неё уже не прочесть."
  def capture(command, state) do
    {module, fun, args} = unwrap(command)
    before(Map.fetch!(@commands, {module, fun}), args, state)
  end

  @doc "После команды, в её транзакции: записи журнала."
  def record!(command, captured, reply, old, new, events) do
    {module, fun, args} = unwrap(command)

    ctx = %{
      args: args,
      before: captured,
      reply: reply,
      old: old,
      new: new,
      events: events,
      guild_id: old.guild.id
    }

    for {actor, entry} <- entries(Map.fetch!(@commands, {module, fun}), ctx),
        do: AuditLog.record!(old.guild.id, actor, entry)

    :ok
  end

  # Обёртки: транзакция структуры (Р86) и ветка в архиве (Р360) — журнал пишет команда внутри.
  defp unwrap({Server, :structured, [inner]}), do: unwrap(inner)
  defp unwrap({ThreadCommands, :at, [_channel_id, inner]}), do: unwrap(inner)
  defp unwrap(command), do: command

  # --- До команды ---

  defp before(:invite_delete, [_actor, code], _state),
    do: Repo.get(Kitsulan.Guilds.Invite, Kitsulan.Secret.canonical_code(code))

  defp before(:messages_delete, [actor, channel_id, ids], _state) do
    for m <- Kitsulan.Messages.Store.found(channel_id, Enum.uniq(ids)),
        m.author_id != actor,
        reduce: %{},
        do: (acc -> Map.update(acc, message_author(m), 1, &(&1 + 1)))
  end

  defp before(pin, [_actor, channel_id, message_id], _state)
       when pin in [:message_pin, :message_unpin] do
    case Kitsulan.Messages.Store.fetch(channel_id, message_id) do
      {:ok, message} -> message_author(message)
      _ -> 0
    end
  end

  defp before(:thread_update, [_actor, thread_id, _changes], state), do: thread(state, thread_id)
  defp before(:thread_delete, [_actor, thread_id], state), do: thread(state, thread_id)

  defp before(:webhook, [_, channel, :rename, id | _], _) do
    import Ecto.Query, only: [from: 2]

    Repo.one(
      from h in "incoming_webhooks",
        where: h.channel_id == ^channel and h.id == ^id,
        select: h.name
    )
  end

  defp before(:follow_delete, [_actor, _channel_id, follow_id], _state),
    do: Kitsulan.News.view_of(follow_id)

  defp before(:voice_move, [_actor, user_id, _channel_id], state),
    do: Voice.channel_of(state, user_id)

  defp before(:voice_move, [_actor, user_id, _channel_id, connection_id], state),
    do: Voice.channel_of(state, user_id, connection_id)

  defp before(_projection, _args, _state), do: nil

  defp thread(state, thread_id),
    do: state.threads[thread_id] || Kitsulan.Threads.load(state.guild.id, thread_id)

  # --- Записи ---

  defp entries(:guild_update, %{args: [actor | _]} = ctx) do
    changes = diff(ctx.old.guild, ctx.new.guild, @guild_fields)
    if changes == %{}, do: [], else: [{rpc(actor), guild_entry("guild.update", ctx, changes)}]
  end

  defp entries(:lobby_update, %{args: [actor | _], reply: {:updated, version, _page}} = ctx) do
    changes = %{"lobby_version" => [ctx.old.lobby.version, version]}
    [{rpc(actor), guild_entry("guild.update", ctx, changes)}]
  end

  defp entries(:inherit, %{args: [reason], reply: heir} = ctx) when is_integer(heir) do
    entry =
      guild_entry("guild.ownership_inherited", ctx, %{
        "owner_id" => [ctx.old.guild.owner_id, heir]
      })

    [{:server, Map.put(entry, :reason, Kitsulan.Guilds.Heirs.code(reason))}]
  end

  defp entries(:channel_create, %{args: [actor | _], reply: %{id: _} = channel}) do
    [{rpc(actor), channel_entry("channel.create", channel, created(channel, @channel_fields))}]
  end

  defp entries(:channel_update, %{args: [actor, channel_id | _]} = ctx) do
    with %{} = old <- ctx.old.channels[channel_id],
         %{} = new <- ctx.new.channels[channel_id],
         changes when changes != %{} <- diff(old, new, @channel_fields) do
      [{rpc(actor), channel_entry("channel.update", new, changes)}]
    else
      _ -> []
    end
  end

  defp entries(:channel_delete, %{args: [actor, channel_id]} = ctx) do
    case ctx.old.channels[channel_id] do
      nil -> []
      old -> [{rpc(actor), channel_entry("channel.delete", old, deleted(old, @channel_fields))}]
    end
  end

  # Переопределения: разница по всем каналам — команда может задеть и каналы категории.
  defp entries(:overwrites, %{args: [actor | _]} = ctx) do
    for {id, new} <- ctx.new.channels,
        Map.has_key?(ctx.old.channels, id),
        entry <- overwrite_entries(ctx, ctx.old.channels[id], new),
        do: {rpc(actor), entry}
  end

  defp entries(:bot_role, %{args: [actor | _], events: [{:role_created, role} | _]} = ctx),
    do: entries(:role_create, %{ctx | args: [actor], reply: role})

  defp entries(:bot_role, %{args: [actor | _], events: [{:role_updated, role} | _]} = ctx),
    do: entries(:role_update, %{ctx | args: [actor, role.id]})

  defp entries(:bot_role, %{args: [actor | _], events: [{:role_deleted, id} | _]} = ctx),
    do: entries(:role_delete, %{ctx | args: [actor, id]})

  defp entries(:retired_role, %{events: events, old: old}) do
    for {:role_deleted, id} <- events,
        role = Map.fetch!(old.roles, id),
        do: {:server, role_entry("role.delete", role, deleted(role, @role_fields))}
  end

  defp entries(:role_create, %{args: [actor | _], reply: %{id: _} = role}),
    do: [{rpc(actor), role_entry("role.create", role, created(role, @role_fields))}]

  defp entries(:role_update, %{args: [actor, role_id | _]} = ctx) do
    with %{} = old <- ctx.old.roles[role_id],
         %{} = new <- ctx.new.roles[role_id],
         changes when changes != %{} <- diff(old, new, @role_fields) do
      [{rpc(actor), role_entry("role.update", new, changes)}]
    else
      _ -> []
    end
  end

  defp entries(:role_delete, %{args: [actor, role_id]} = ctx) do
    case ctx.old.roles[role_id] do
      nil -> []
      old -> [{rpc(actor), role_entry("role.delete", old, deleted(old, @role_fields))}]
    end
  end

  defp entries(:role_positions, %{args: [actor | _]} = ctx) do
    for {id, new} <- ctx.new.roles,
        old = ctx.old.roles[id],
        changes = diff(old, new, [:position, :hoist_position]),
        changes != %{},
        do: {rpc(actor), role_entry("role.update", new, changes)}
  end

  defp entries(:member_update, %{args: [actor, user_id, attrs]} = ctx) do
    with %{} = old <- ctx.old.members[user_id],
         %{} = new <- ctx.new.members[user_id] do
      update = diff(old, new, @member_fields)

      reason =
        if Map.has_key?(update, "timeout_until_ms"),
          do: Map.get(attrs, :timeout_reason) || "",
          else: ""

      roles =
        if Enum.sort(old.role_ids) != Enum.sort(new.role_ids),
          do: %{"role_ids" => [Enum.sort(old.role_ids), Enum.sort(new.role_ids)]},
          else: %{}

      [
        update != %{} && {rpc(actor), member_entry("member.update", user_id, update, reason)},
        roles != %{} && {rpc(actor), member_entry("member.roles", user_id, roles, "")}
      ]
      |> Enum.filter(& &1)
    else
      _ -> []
    end
  end

  defp entries(:member_kick, %{args: [actor, user_id | rest]}),
    do: [{rpc(actor), member_entry("member.kick", user_id, %{}, List.first(rest) || "")}]

  defp entries(:member_ban, %{args: [actor, user_id, reason | rest]} = ctx) do
    opts = List.first(rest) || %{}
    delete_s = Map.get(opts, :delete_message_s, 0)
    expires = Map.get(ctx.new.bans, user_id)

    entry =
      member_entry(
        "member.ban",
        user_id,
        if(expires, do: %{"expires_at_ms" => [nil, expires]}, else: %{}),
        reason
      )

    [
      {rpc(actor),
       if(delete_s > 0,
         do: Map.put(entry, :options, %{"delete_message_s" => delete_s}),
         else: entry
       )}
    ]
  end

  defp entries(:member_unban, %{args: [actor, user_id]} = ctx) do
    if Map.has_key?(ctx.old.bans, user_id),
      do: [{rpc(actor), member_entry("member.unban", user_id, %{}, "")}],
      else: []
  end

  defp entries(:voice_move, %{args: [actor, user_id, channel_id, _connection_id]} = ctx),
    do: entries(:voice_move, %{ctx | args: [actor, user_id, channel_id]})

  defp entries(:voice_move, %{args: [actor, user_id, channel_id], before: from})
       when is_integer(from) do
    {kind, options} =
      if channel_id == 0,
        do: {"member.disconnect", %{"channel_id" => from, "count" => 1}},
        else: {"member.move", %{"channel_id" => channel_id, "count" => 1}}

    [{rpc(actor), user_id |> member_entry_base(kind) |> Map.put(:options, options)}]
  end

  defp entries(:invite_create, %{args: [actor | _], reply: %{code: _} = invite}),
    do: [{rpc(actor), invite_entry("invite.create", invite)}]

  defp entries(:invite_delete, %{args: [actor | _], before: %{code: _} = invite}),
    do: [{rpc(actor), invite_entry("invite.delete", invite)}]

  defp entries(:emoji_create, %{args: [actor | _], reply: {created, _failed}}) do
    for emoji <- created,
        do:
          {rpc(actor),
           expression_entry("emoji.create", "emoji", emoji, created(emoji, @emoji_fields))}
  end

  defp entries(:emoji_update, %{args: [actor, id | _]} = ctx),
    do:
      expression_update(
        "emoji.update",
        "emoji",
        actor,
        ctx.old.emojis[id],
        ctx.new.emojis[id],
        @emoji_fields
      )

  defp entries(:emoji_delete, %{args: [actor, id]} = ctx),
    do: expression_delete("emoji.delete", "emoji", actor, ctx.old.emojis[id], @emoji_fields)

  defp entries(:sticker_create, %{args: [actor | _], reply: %{id: _} = sticker}),
    do: [
      {rpc(actor),
       expression_entry("sticker.create", "sticker", sticker, created(sticker, @sticker_fields))}
    ]

  defp entries(:sticker_update, %{args: [actor, id | _]} = ctx),
    do:
      expression_update(
        "sticker.update",
        "sticker",
        actor,
        ctx.old.stickers[id],
        ctx.new.stickers[id],
        @sticker_fields
      )

  defp entries(:sticker_delete, %{args: [actor, id]} = ctx),
    do:
      expression_delete("sticker.delete", "sticker", actor, ctx.old.stickers[id], @sticker_fields)

  defp entries(:webhook, %{args: [_, _, :list | _]}), do: []

  defp entries(:webhook, %{args: [actor, channel, op | _], reply: hook, before: old_name}) do
    changes =
      case op do
        :rename -> %{"name" => [old_name, hook.name]}
        :create -> %{"name" => [nil, hook.name]}
        :delete -> %{"name" => [hook.name, nil]}
        :rotate -> %{}
      end

    [
      {rpc(actor),
       %{
         kind: "webhook.#{op}",
         target_kind: "webhook",
         target_id: hook.id,
         target_name: hook.name,
         changes: changes,
         options: %{"channel_id" => channel}
       }}
    ]
  end

  defp entries(:follow_create, %{args: [actor, channel_id, source], reply: %{id: id}}) do
    [
      {rpc(actor),
       %{
         kind: "follow.create",
         target_kind: "follow",
         target_id: id,
         target_name: "#{source.guild_name} ##{source.channel_name}",
         options: %{"channel_id" => channel_id}
       }}
    ]
  end

  defp entries(:follow_delete, %{args: [actor, channel_id, follow_id], before: %{} = view}) do
    [
      {rpc(actor),
       %{
         kind: "follow.delete",
         target_kind: "follow",
         target_id: follow_id,
         target_name: "#{view.source_guild_name} ##{view.source_channel_name}",
         options: %{"channel_id" => channel_id}
       }}
    ]
  end

  # Чужое удалил модератор: один автор — запись о нём, несколько — массовое удаление в канале.
  defp entries(:messages_delete, %{args: [actor, channel_id, _ids], before: authors} = ctx)
       when map_size(authors) > 0 do
    count = authors |> Map.values() |> Enum.sum()
    options = %{"channel_id" => channel_id, "count" => count}

    case Map.keys(authors) do
      [author] ->
        [
          {rpc(actor), author |> message_target("message.delete") |> Map.put(:options, options)}
        ]

      _several ->
        [{rpc(actor), channel_target("message.bulk_delete", ctx, channel_id, options)}]
    end
  end

  defp entries(
         :messages_clear,
         %{args: [actor, channel_id | _], reply: %{deleted_count: count}} = ctx
       )
       when count > 0 do
    [
      {rpc(actor),
       channel_target("message.bulk_delete", ctx, channel_id, %{
         "channel_id" => channel_id,
         "count" => count
       })}
    ]
  end

  defp entries(:messages_purge, %{args: [channel_id, _author, _since, actor], reply: count} = ctx)
       when count > 0 do
    actor = if actor in [nil, 0], do: :server, else: {:rpc, actor}

    [
      {actor,
       channel_target("message.bulk_delete", ctx, channel_id, %{
         "channel_id" => channel_id,
         "count" => count
       })}
    ]
  end

  defp entries(pin, %{args: [actor, channel_id, message_id], before: author, events: [_ | _]})
       when pin in [:message_pin, :message_unpin] do
    kind = if pin == :message_pin, do: "message.pin", else: "message.unpin"

    [
      {rpc(actor),
       author
       |> message_target(kind)
       |> Map.put(:options, %{"channel_id" => channel_id, "message_id" => message_id})}
    ]
  end

  defp entries(:thread_create, %{args: [actor | _], events: events}) do
    for {:thread_created, thread} <- events,
        do: {rpc(actor), thread_entry("thread.create", thread, created(thread, @thread_fields))}
  end

  defp entries(:thread_update, %{args: [actor | _], before: %{} = old, events: events, old: state}) do
    # При замене закрепления меняются оба поста.
    for {:thread_updated, new} <- events,
        previous = if(new.id == old.id, do: old, else: state.threads[new.id]),
        changes = diff(previous, new, @thread_fields),
        changes != %{},
        do: {rpc(actor), thread_entry("thread.update", new, changes)}
  end

  defp entries(:thread_delete, %{args: [actor | _], before: %{} = old}),
    do: [{rpc(actor), thread_entry("thread.delete", old, deleted(old, @thread_fields))}]

  defp entries(_projection, _ctx), do: []

  # --- Записи по видам целей ---

  defp rpc(actor), do: {:rpc, actor}

  defp guild_entry(kind, ctx, changes),
    do: %{
      kind: kind,
      target_kind: "guild",
      target_id: ctx.guild_id,
      target_name: ctx.new.guild.name,
      changes: changes
    }

  defp channel_entry(kind, channel, changes) do
    %{
      kind: kind,
      target_kind: "channel",
      target_id: channel.id,
      target_name: channel.name,
      changes: changes,
      options: %{"channel_kind" => Atom.to_string(channel.kind)}
    }
  end

  defp channel_target(kind, ctx, channel_id, options) do
    channel = ctx.old.channels[channel_id] || ctx.old.threads[channel_id]

    %{
      kind: kind,
      target_kind: "channel",
      target_id: channel_id,
      target_name: (channel && channel.name) || "",
      options: options
    }
  end

  defp role_entry(kind, role, changes),
    do: %{
      kind: kind,
      target_kind: "role",
      target_id: role.id,
      target_name: role.name,
      changes: changes,
      options: %{"role_name" => role.name}
    }

  # Снимок вебхука сохраняется и после отзыва. У копий новостей тоже нет пользователя.
  defp message_author(%{webhook: %{"id" => id, "name" => name}}), do: {:webhook, id, name}
  defp message_author(message), do: message.author_id || 0

  defp message_target({:webhook, id, name}, kind),
    do: %{kind: kind, target_kind: "webhook", target_id: id, target_name: name}

  defp message_target(author, kind), do: member_entry_base(author, kind)

  defp member_entry_base(user_id, kind),
    do: %{kind: kind, target_kind: "user", target_id: user_id}

  defp member_entry(kind, user_id, changes, reason),
    do: user_id |> member_entry_base(kind) |> Map.merge(%{changes: changes, reason: reason || ""})

  defp invite_entry(kind, invite) do
    expires_in_s =
      if invite.expires_at,
        do: max(DateTime.diff(invite.expires_at, invite.inserted_at || DateTime.utc_now()), 0),
        else: 0

    %{
      kind: kind,
      target_kind: "invite",
      target_id: 0,
      options: %{
        "invite_code" => invite.code,
        "channel_id" => invite.channel_id || 0,
        "inviter_id" => invite.inviter_id || 0,
        "expires_in_s" => expires_in_s,
        "max_uses" => invite.max_uses,
        "temporary" => invite.temporary
      }
    }
  end

  defp expression_entry(kind, target_kind, item, changes),
    do: %{
      kind: kind,
      target_kind: target_kind,
      target_id: item.id,
      target_name: item.name,
      changes: changes
    }

  defp expression_update(kind, target_kind, actor, %{} = old, %{} = new, fields) do
    case diff(old, new, fields) do
      changes when changes == %{} -> []
      changes -> [{rpc(actor), expression_entry(kind, target_kind, new, changes)}]
    end
  end

  defp expression_update(_kind, _target_kind, _actor, _old, _new, _fields), do: []

  defp expression_delete(kind, target_kind, actor, %{} = old, fields),
    do: [{rpc(actor), expression_entry(kind, target_kind, old, deleted(old, fields))}]

  defp expression_delete(_kind, _target_kind, _actor, _old, _fields), do: []

  defp thread_entry(kind, thread, changes) do
    %{
      kind: kind,
      target_kind: "thread",
      target_id: thread.id,
      target_name: thread.name,
      changes: Map.put(changes, "thread_kind", kind_change(kind, thread.kind)),
      options: %{"channel_id" => thread.parent_id, "private_thread" => thread.kind == :private}
    }
  end

  defp kind_change("thread.delete", kind), do: [Atom.to_string(kind), nil]
  defp kind_change("thread.create", kind), do: [nil, Atom.to_string(kind)]
  defp kind_change(_update, kind), do: [Atom.to_string(kind), Atom.to_string(kind)]

  defp overwrite_entries(ctx, old, new) do
    before = Map.new(old.overwrites, &{{&1.target, &1.target_id}, &1})
    now = Map.new(new.overwrites, &{{&1.target, &1.target_id}, &1})

    keys = Enum.uniq(Map.keys(before) ++ Map.keys(now))

    for key <- keys, overwrite_changed?(before[key], now[key]) do
      {target, target_id} = key
      was = before[key]
      is = now[key]

      {kind, changes} =
        cond do
          was == nil ->
            {"overwrite.create", %{"allow" => [nil, is.allow], "deny" => [nil, is.deny]}}

          is == nil ->
            {"overwrite.delete", %{"allow" => [was.allow, nil], "deny" => [was.deny, nil]}}

          true ->
            {"overwrite.update",
             %{"allow" => [was.allow, is.allow], "deny" => [was.deny, is.deny]}}
        end

      role_name =
        if target == :role,
          do: (ctx.new.roles[target_id] || ctx.old.roles[target_id] || %{name: ""}).name,
          else: ""

      %{
        kind: kind,
        target_kind: "channel",
        target_id: new.id,
        target_name: new.name,
        changes: changes,
        options: %{
          "channel_id" => new.id,
          "channel_kind" => Atom.to_string(new.kind),
          "overwrite_target" => Atom.to_string(target),
          "overwrite_target_id" => target_id,
          "role_name" => role_name
        }
      }
    end
  end

  defp overwrite_changed?(nil, nil), do: false
  defp overwrite_changed?(nil, _is), do: true
  defp overwrite_changed?(_was, nil), do: true
  defp overwrite_changed?(was, is), do: was.allow != is.allow or was.deny != is.deny

  # --- Поля ---

  # Снимок созданного и удалённого — поля со значением (`false` и 0 — тоже значения).
  defp created(item, fields), do: snapshot(item, fields, &[nil, &1])
  defp deleted(item, fields), do: snapshot(item, fields, &[&1, nil])

  defp snapshot(item, fields, pair) do
    Enum.reduce(fields, %{}, fn field, acc ->
      case value(field, Map.get(item, field)) do
        nil -> acc
        value -> Map.put(acc, Atom.to_string(field), pair.(value))
      end
    end)
  end

  defp diff(old, new, fields) do
    Enum.reduce(fields, %{}, fn field, acc ->
      was = value(field, Map.get(old, field))
      is = value(field, Map.get(new, field))
      if was == is, do: acc, else: Map.put(acc, Atom.to_string(field), [was, is])
    end)
  end

  # Значение поля для журнала: id — 0, если нет; картинка — hex; перечисление — именем; время — мс.
  defp value(field, nil) do
    name = Atom.to_string(field)
    if String.ends_with?(name, "_id"), do: 0, else: nil
  end

  defp value(:forum, settings), do: Ecto.embedded_dump(settings, :json)

  defp value(field, value) when is_binary(value) do
    if String.ends_with?(Atom.to_string(field), "_blake3"),
      do: Base.encode16(value, case: :lower),
      else: value
  end

  defp value(_field, value) when is_boolean(value), do: value
  defp value(_field, value) when is_atom(value), do: Atom.to_string(value)
  defp value(_field, %DateTime{} = value), do: DateTime.to_unix(value, :millisecond)
  defp value(field, values) when is_list(values), do: Enum.map(values, &value(field, &1))
  defp value(_field, value), do: value
end
