defmodule KitsulanWeb.Rpc.Proto do
  @moduledoc """
  Доменные структуры ядра → сообщения контракта и обратно. Одно место для
  перечислений: атомы домена (`:invite_only`) против значений Protobuf
  (`:REGISTRATION_MODE_INVITE_ONLY`).
  """

  alias Kitsulan.Common.V1, as: Common
  alias Kitsulan.Identity.V1, as: IdentityV1
  alias Kitsulan.Settings.AccountFields
  alias Kitsulan.Instance.V1, as: InstanceV1

  @registration %{
    open: :REGISTRATION_MODE_OPEN,
    invite_only: :REGISTRATION_MODE_INVITE_ONLY,
    closed: :REGISTRATION_MODE_CLOSED
  }

  @client_kinds %{
    unspecified: :CLIENT_KIND_UNSPECIFIED,
    desktop: :CLIENT_KIND_DESKTOP,
    web: :CLIENT_KIND_WEB,
    mobile: :CLIENT_KIND_MOBILE,
    bot: :CLIENT_KIND_BOT
  }

  @credential_kinds %{
    password: :CREDENTIAL_KIND_PASSWORD,
    passkey: :CREDENTIAL_KIND_PASSKEY,
    email: :CREDENTIAL_KIND_EMAIL,
    phone: :CREDENTIAL_KIND_PHONE,
    totp: :CREDENTIAL_KIND_TOTP
  }

  # --- Инстанс ---

  def instance_info(info),
    do: %Common.InstanceInfo{
      public_key: info.public_key,
      mldsa44_public_key: info.mldsa44_public_key,
      key_binding: info.key_binding,
      name: info.name,
      description: info.description,
      icon_blake3: info.icon_blake3 || "",
      background_blake3: info.background_blake3 || "",
      passkeys: Kitsulan.Identity.Passkeys.available?()
    }

  @doc """
  Картинки для гостя (Р289, Р291): адрес с ключом узла гостя (Р366, `Kitsulan.Files.public_image/1`);
  `nil` и файлы без Kitsunebi пропускаются.
  """
  def public_images(hashes) do
    for hash <- hashes,
        hash != nil,
        {:ok, image} <- [Kitsulan.Files.public_image(hash)] do
      %Common.PublicImage{blake3: hash, url: image.url, expires_at_ms: image.expires_at * 1000}
    end
  end

  def registration(mode), do: Map.fetch!(@registration, mode)

  @doc "UNSPECIFIED и незаданное → nil: решает вызывающий."
  def registration_mode(nil), do: nil
  def registration_mode(:REGISTRATION_MODE_UNSPECIFIED), do: nil

  def registration_mode(value) do
    Enum.find_value(@registration, fn {mode, proto} -> if proto == value, do: mode end)
  end

  def limits(limits), do: struct!(InstanceV1.InstanceLimits, limits)

  # --- Личность ---

  def user(user, scope \\ :public) do
    %IdentityV1.User{
      user_id: user.id,
      username: user.username,
      display_name: user.display_name,
      mention_flags: user.mention_flags,
      avatar_blake3: user.avatar_blake3 || "",
      banner_blake3: if(scope in [:own, :profile], do: user.banner_blake3 || "", else: ""),
      # Видимость административного значка задаёт ProfileAbout.
      flags: if(scope == :own, do: user.flags, else: Bitwise.band(user.flags, Bitwise.bnot(4)))
    }
  end

  def session(%{device: device, reactivation_ticket: ticket}) do
    %IdentityV1.Session{
      reactivation_ticket: ticket,
      expires_at_ms: to_ms(device.reactivation_until)
    }
  end

  def session(%{device: device, token: token}) do
    %IdentityV1.Session{token: token, device_id: device.id, expires_at_ms: 0}
  end

  def device(device, current_device_id) do
    %IdentityV1.Device{
      device_id: device.id,
      name: device.name,
      kind: Map.fetch!(@client_kinds, device.client_kind),
      last_seen_at_ms: to_ms(device.last_seen_at),
      current: device.id == current_device_id
    }
  end

  @doc "Билет на аватары и баннеры (`kitsulan:instance`, Р22) из `Kitsulan.Files.ticket/2`."
  def profile_images_ticket(ticket) do
    %IdentityV1.ProfileImagesTicket{
      blob_url: ticket.url,
      passport: ticket.passport,
      expires_at_ms: ticket.expires_at * 1000
    }
  end

  def credential(credential) do
    %IdentityV1.Credential{
      credential_id: credential.id,
      kind: Map.fetch!(@credential_kinds, credential.kind),
      label: credential.label,
      can_login: credential.can_login,
      can_recover: credential.can_recover,
      last_used_at_ms: to_ms(credential.last_used_at),
      created_at_ms: to_ms(credential.inserted_at)
    }
  end

  # --- Passkey (Ш5.5) ---

  @doc """
  Подтверждение действия из `oneof confirmation` запроса (Ш5.5): пароль или ответ ключа; ничего —
  пустой пароль, он не подойдёт.
  """
  @spec proof({atom(), term()} | nil) :: Kitsulan.Identity.proof()
  def proof({:passkey, %IdentityV1.PasskeyAssertion{} = passkey}),
    do: {:passkey, assertion(passkey)}

  def proof({_password, password}) when is_binary(password), do: password
  def proof(nil), do: ""

  @doc "Ответ ключа — в `t:Kitsulan.Identity.Passkeys.assertion/0`."
  def assertion(%IdentityV1.PasskeyAssertion{} = a) do
    %{
      challenge: a.challenge,
      credential_id: a.credential_id,
      client_data_json: a.client_data_json,
      authenticator_data: a.authenticator_data,
      signature: a.signature,
      user_handle: a.user_handle
    }
  end

  def assertion(nil), do: assertion(%IdentityV1.PasskeyAssertion{})

  def passkey_options(options) do
    %IdentityV1.PasskeyRequestOptions{
      challenge: options.challenge,
      rp_id: options.rp_id,
      timeout_ms: options.timeout_ms,
      allow_credential_ids: options.allow
    }
  end

  @doc "Варианты ответа ключа через ядро (Р334) — из строки просьбы, в `oneof options`."
  def passkey_relay_options(:get, blob),
    do: {:request, IdentityV1.PasskeyRequestOptions.decode(blob)}

  def passkey_relay_options(:create, blob),
    do: {:creation, IdentityV1.PasskeyCreationOptions.decode(blob)}

  @doc "Ответ ключа через ядро (Р334) — из строки просьбы, в `oneof response`."
  def passkey_relay_response(:get, blob),
    do: {:assertion, IdentityV1.PasskeyAssertion.decode(blob)}

  def passkey_relay_response(:create, blob),
    do: {:attestation, IdentityV1.PasskeyAttestation.decode(blob)}

  @doc "Клиент устройства — в `common.v1.ClientInfo`."
  def client_info(kind, version),
    do: %Common.ClientInfo{kind: Map.fetch!(@client_kinds, kind), version: version}

  @doc "Устройство из запроса входа: имя и `ClientInfo` (может отсутствовать)."
  def device_attrs(name, client, remote_ip \\ "") do
    client = client || %Common.ClientInfo{}

    kind =
      Enum.find_value(@client_kinds, :unspecified, fn {kind, proto} ->
        if proto == client.kind, do: kind
      end)

    %{name: name, client_kind: kind, client_version: client.version, remote_ip: remote_ip}
  end

  # --- Гильдии ---

  @channel_kinds %{
    text: :CHANNEL_KIND_TEXT,
    voice: :CHANNEL_KIND_VOICE,
    category: :CHANNEL_KIND_CATEGORY,
    releases: :CHANNEL_KIND_RELEASES,
    news: :CHANNEL_KIND_NEWS,
    forum: :CHANNEL_KIND_FORUM,
    media: :CHANNEL_KIND_MEDIA,
    link: :CHANNEL_KIND_LINK,
    stage: :CHANNEL_KIND_STAGE,
    broadcast: :CHANNEL_KIND_BROADCAST
  }

  @overwrite_targets %{role: :OVERWRITE_TARGET_ROLE, member: :OVERWRITE_TARGET_MEMBER}

  @notification_levels %{
    inherit: :NOTIFICATION_LEVEL_UNSPECIFIED,
    all: :NOTIFICATION_LEVEL_ALL,
    mentions: :NOTIFICATION_LEVEL_MENTIONS,
    none: :NOTIFICATION_LEVEL_NONE
  }

  def channel_kind(value), do: from_proto(@channel_kinds, value)

  @doc "Вид канала ядра → контракт; nil — UNSPECIFIED."
  def channel_kind_proto(nil), do: :CHANNEL_KIND_UNSPECIFIED
  def channel_kind_proto(kind), do: Map.fetch!(@channel_kinds, kind)

  @doc "Уровень уведомлений из запроса; незнакомое значение — nil."
  def notification_level(value), do: from_proto(@notification_levels, value)
  def overwrite_target(value), do: from_proto(@overwrite_targets, value)

  @verification_levels %{
    none: :VERIFICATION_LEVEL_NONE,
    low: :VERIFICATION_LEVEL_LOW,
    medium: :VERIFICATION_LEVEL_MEDIUM,
    high: :VERIFICATION_LEVEL_HIGH
  }

  @doc "Уровень проверки из запроса; UNSPECIFIED и незнакомое — nil."
  def verification_level(value), do: from_proto(@verification_levels, value)

  @splash_alignments %{
    center: :SPLASH_CARD_ALIGNMENT_CENTER,
    left: :SPLASH_CARD_ALIGNMENT_LEFT,
    right: :SPLASH_CARD_ALIGNMENT_RIGHT
  }

  def guild(guild) do
    mode = Kitsulan.Guilds.MediaFilter.host_mode()

    %Kitsulan.Guild.V1.Guild{
      guild_id: guild.id,
      name: guild.name,
      description: guild.description,
      icon_blake3: guild.icon_blake3 || "",
      owner_id: guild.owner_id,
      default_notification_level:
        Map.fetch!(@notification_levels, guild.default_notification_level),
      media_filter_mode: Atom.to_string(mode),
      media_filter_required: mode == :strict or (mode == :normal and guild.media_filter_required),
      message_history_cutoff_ms: guild.message_history_cutoff_ms,
      visits_enabled: guild.visits_enabled,
      invites_paused: guild.invites_paused,
      join_from_home: guild.join_from_home,
      heir_ids: guild.heir_ids,
      inherit_after_days: guild.inherit_after_days,
      # Картинки сообщества (Р289).
      banner_blake3: guild.banner_blake3 || "",
      banner_width: guild.banner_width || 0,
      banner_height: guild.banner_height || 0,
      detached_banner: guild.detached_banner,
      splash_blake3: guild.splash_blake3 || "",
      splash_width: guild.splash_width || 0,
      splash_height: guild.splash_height || 0,
      splash_card_alignment: Map.fetch!(@splash_alignments, guild.splash_card_alignment),
      embed_splash_blake3: guild.embed_splash_blake3 || "",
      embed_splash_width: guild.embed_splash_width || 0,
      embed_splash_height: guild.embed_splash_height || 0,
      # Системный и AFK-канал, корона владельца (паритет 2.3, Р364).
      system_channel_id: guild.system_channel_id || 0,
      suppress_join_notices: guild.suppress_join_notices,
      afk_channel_id: guild.afk_channel_id || 0,
      afk_timeout_s: guild.afk_timeout_s,
      hide_owner_crown: guild.hide_owner_crown,
      flexible_channel_names: guild.flexible_channel_names,
      verification_level: Map.fetch!(@verification_levels, guild.verification_level),
      nsfw: guild.nsfw,
      content_warning: guild.content_warning,
      content_warning_text: guild.content_warning_text,
      member_dms_disabled: guild.member_dms_disabled,
      allow_emoji_cloning: guild.allow_emoji_cloning,
      allow_sticker_cloning: guild.allow_sticker_cloning,
      explicit_content_filter: guild.explicit_content_filter,
      vanity_code: guild.vanity_code || "",
      second_factor_required: guild.second_factor_required
    }
  end

  def channel(channel) do
    %Kitsulan.Guild.V1.Channel{
      channel_id: channel.id,
      guild_id: channel.guild_id,
      parent_id: channel.parent_id || 0,
      kind: Map.fetch!(@channel_kinds, channel.kind),
      forum: forum(channel.forum),
      url: channel.url || "",
      name: channel.name,
      topic: channel.topic,
      position: channel.position,
      overwrites: Enum.map(channel.overwrites, &overwrite/1),
      public_archive: %Kitsulan.Guild.V1.PublicArchive{
        enabled: channel.public_archive,
        since_ms: Kitsulan.Time.to_ms(channel.public_since)
      },
      nsfw: channel.nsfw,
      slowmode_ms: channel.slowmode_ms,
      user_limit: channel.user_limit,
      bitrate:
        if(channel.kind in [:voice, :stage, :broadcast],
          do: Kitsulan.Voice.bitrate(channel),
          else: 0
        ),
      e2ee: channel.e2ee,
      voice_node: Kitsulan.Voice.Nodes.known(channel.voice_node_id),
      default_auto_archive_minutes: channel.default_auto_archive_minutes,
      default_thread_slowmode_ms: channel.default_thread_slowmode_ms,
      content_warning: channel.content_warning,
      content_warning_text: channel.content_warning_text,
      voice_connection_limit:
        case channel.kind do
          kind when kind in [:stage, :broadcast] -> 1
          :voice -> channel.voice_connection_limit
          _ -> 0
        end
    }
  end

  alias Kitsulan.Guild.V1, as: GuildV1

  # Полный снимок включает список тегов даже после удаления последнего.
  defp forum(nil), do: nil

  defp forum(settings) do
    tags =
      for tag <- settings.tags do
        %GuildV1.ForumTag{
          id: tag.id,
          name: tag.name,
          moderated: tag.moderated,
          emoji: forum_emoji(tag)
        }
      end

    %GuildV1.ForumSettings{
      layout: GuildV1.ForumLayout.key(settings.layout),
      sort: GuildV1.ForumSort.key(settings.sort),
      feedback: settings.feedback,
      require_tag: settings.require_tag,
      match_all: settings.match_all,
      hide_downloads: settings.hide_downloads,
      default_reaction: forum_emoji(settings),
      tag_change: {:available_tags, %GuildV1.ForumTags{tags: tags}}
    }
  end

  defp forum_emoji(%{emoji_id: 0, emoji_name: ""}), do: nil

  defp forum_emoji(value),
    do: %GuildV1.ForumEmoji{emoji_id: value.emoji_id, emoji_name: value.emoji_name}

  @public_archive_modes %{
    off: :PUBLIC_ARCHIVE_MODE_OFF,
    whole_history: :PUBLIC_ARCHIVE_MODE_WHOLE_HISTORY,
    from_now: :PUBLIC_ARCHIVE_MODE_FROM_NOW
  }

  @doc "Режим публичного архива из запроса; UNSPECIFIED и незнакомое — nil."
  def public_archive_mode(value), do: from_proto(@public_archive_modes, value)

  def overwrite(overwrite) do
    %Kitsulan.Guild.V1.PermissionOverwrite{
      target: Map.fetch!(@overwrite_targets, overwrite.target),
      target_id: overwrite.target_id,
      allow: overwrite.allow,
      deny: overwrite.deny
    }
  end

  @doc "В открытой части профиля нет идентификатора зоны и настроек видимости."
  def profile_about(user) do
    badges = Kitsulan.InstanceBadges.for_user(user.id)
    visible = Enum.reject(badges, &(&1.id in user.hidden_instance_badges))
    about(user, visible)
  end

  defp about(user, badges),
    do: %Kitsulan.Identity.V1.ProfileAbout{
      instance_badges: Enum.map(badges, &struct!(Kitsulan.Identity.V1.InstanceBadge, &1)),
      bio: user.bio || "",
      pronouns: user.pronouns || "",
      accent_color: user.accent_color,
      admin_badge_visible: Kitsulan.Identity.admin?(user) and not user.hide_admin_badge
    }

  def own_profile_about(user) do
    badges = Kitsulan.InstanceBadges.for_user(user.id)

    %{
      about(user, badges)
      | hidden_instance_badge_ids: user.hidden_instance_badges,
        timezone: user.timezone,
        timezone_privacy_flags: user.timezone_privacy_flags,
        hide_admin_badge: user.hide_admin_badge
    }
  end

  @doc "Свой эмодзи сообщества (Р292)."
  def guild_emoji(emoji) do
    %Kitsulan.Guild.V1.GuildEmoji{
      emoji_id: emoji.id,
      guild_id: emoji.guild_id,
      name: emoji.name,
      blake3: emoji.blake3,
      animated: emoji.animated,
      creator_id: emoji.creator_id || 0
    }
  end

  @doc "Стикер сообщества (Р292)."
  def guild_sticker(sticker) do
    %Kitsulan.Guild.V1.GuildSticker{
      sticker_id: sticker.id,
      guild_id: sticker.guild_id,
      name: sticker.name,
      description: sticker.description,
      tags: sticker.tags,
      blake3: sticker.blake3,
      animated: sticker.animated,
      creator_id: sticker.creator_id || 0
    }
  end

  @doc """
  Запись журнала сообщества (паритет 2.1, Р363): «было → стало» — JSON; целые больше 2^53 — строкой, иначе
  клиенту на JavaScript их не прочесть без потерь.
  """
  def audit_entry(entry) do
    options = entry.options || %{}

    %Kitsulan.Guild.V1.AuditEntry{
      entry_id: entry.id,
      action: Kitsulan.Guilds.AuditLog.action(entry.kind),
      actor_id: entry.actor_id || 0,
      target_id: entry.target_id,
      target_name: entry.target_name,
      reason: entry.reason,
      changes:
        for {key, [old, new]} <- Enum.sort(entry.changes || %{}) do
          %Kitsulan.Guild.V1.AuditChange{
            key: key,
            old_json: audit_json(old),
            new_json: audit_json(new)
          }
        end,
      options: %Kitsulan.Guild.V1.AuditOptions{
        channel_id: options["channel_id"] || 0,
        count: options["count"] || 0,
        delete_message_s: options["delete_message_s"] || 0,
        message_id: options["message_id"] || 0,
        channel_kind: audit_enum("CHANNEL_KIND", options["channel_kind"]),
        overwrite_target: audit_enum("OVERWRITE_TARGET", options["overwrite_target"]),
        overwrite_target_id: options["overwrite_target_id"] || 0,
        role_name: options["role_name"] || "",
        invite_code: options["invite_code"] || "",
        inviter_id: options["inviter_id"] || 0,
        expires_in_s: options["expires_in_s"] || 0,
        max_uses: options["max_uses"] || 0,
        temporary: options["temporary"] == true,
        private_thread: options["private_thread"] == true,
        incoming_webhook: entry.target_kind == "webhook",
        webhook_url_rotated: entry.kind == "webhook.rotate"
      }
    }
  end

  @json_safe 9_007_199_254_740_991

  defp audit_json(nil), do: ""
  defp audit_json(value), do: value |> json_safe() |> JSON.encode!()

  defp json_safe(n) when is_integer(n) and abs(n) > @json_safe, do: Integer.to_string(n)
  defp json_safe(list) when is_list(list), do: Enum.map(list, &json_safe/1)
  defp json_safe(map) when is_map(map), do: Map.new(map, fn {k, v} -> {k, json_safe(v)} end)
  defp json_safe(value), do: value

  # Вид канала и цель переопределения хранятся именами (`text`, `role`) — в перечисление контракта.
  defp audit_enum(prefix, nil), do: :"#{prefix}_UNSPECIFIED"
  defp audit_enum(prefix, name), do: :"#{prefix}_#{String.upcase(name)}"

  @doc "Почему есть или нет права (Р361): `Kitsulan.Guilds.Permissions.explain/3` → `PermissionVerdict`."
  def permission_verdict(verdict) do
    %Kitsulan.Guild.V1.PermissionVerdict{
      permission:
        Kitsulan.Guild.V1.Permission.key(Kitsulan.Guilds.Permissions.bits()[verdict.permission]),
      allowed: verdict.allowed,
      source: :"PERMISSION_SOURCE_#{verdict.source |> Atom.to_string() |> String.upcase()}",
      source_id: verdict.source_id,
      source_channel_id: verdict.source_channel_id
    }
  end

  def role(role) do
    %Kitsulan.Guild.V1.Role{
      role_id: role.id,
      bot_id: role.bot_id || 0,
      guild_id: role.guild_id,
      name: role.name,
      color: role.color,
      position: role.position,
      permissions: role.permissions,
      hoist: role.hoist,
      hoist_position: role.hoist_position,
      mentionable: role.mentionable,
      icon_blake3: role.icon_blake3 || "",
      unicode_emoji: role.unicode_emoji || ""
    }
  end

  def member(member, viewer \\ nil) do
    %Kitsulan.Guild.V1.Member{
      guild_id: member.guild_id,
      user_id: member.user_id,
      nickname: member.nickname,
      avatar_blake3: member.avatar_blake3 || "",
      banner_blake3: if(viewer == member.user_id, do: member.banner_blake3 || "", else: ""),
      profile_flags: member.profile_flags,
      mention_flags: member.mention_flags,
      role_ids: member.role_ids,
      joined_at_ms: to_ms(member.joined_at),
      voice_mute: member.voice_mute,
      voice_deaf: member.voice_deaf,
      timeout_until_ms: Kitsulan.Guilds.Timeouts.live(member)
    }
  end

  def invite(invite) do
    %Kitsulan.Guild.V1.Invite{
      code: invite.code,
      guild_id: invite.guild_id,
      channel_id: invite.channel_id || 0,
      inviter_id: invite.inviter_id || 0,
      expires_at_ms: to_ms(invite.expires_at),
      max_uses: invite.max_uses,
      uses: invite.uses,
      created_at_ms: to_ms(invite.inserted_at),
      allow_visit: invite.allow_visit,
      temporary: invite.temporary
    }
  end

  def ban(ban) do
    %Kitsulan.Guild.V1.Ban{
      user_id: ban.user_id,
      reason: ban.reason,
      banned_by_id: ban.banned_by_id || 0,
      banned_at_ms: to_ms(ban.inserted_at),
      expires_at_ms: if(ban.expires_at, do: to_ms(ban.expires_at), else: 0)
    }
  end

  # --- Сообщения ---

  @doc """
  Сообщение глазами `viewer_id`: `nonce` видит только автор. `guild_id` —
  из запроса или события (0 — личный канал): в строке сообщения его нет.
  """
  def message(message, guild_id, viewer_id, replies) do
    %Kitsulan.Message.V1.Message{
      message_id: message.id,
      guild_id: guild_id,
      channel_id: message.channel_id,
      visit_inserted_at_ms: Map.get(message, :visit_inserted_at_ms, 0),
      author_id: message.author_id || 0,
      content: message.content,
      edited_at_ms: to_ms(message.edited_at),
      reply_to: reply_preview(message.reply_to_id, replies),
      mention_user_ids: message.mention_user_ids,
      mention_role_ids: message.mention_role_ids,
      mention_everyone: message.mention_everyone,
      nonce: if(message.author_id == viewer_id, do: message.nonce, else: 0),
      reactions: reactions(message, viewer_id),
      pinned_at_ms: to_ms(message.pinned_at),
      # Файлы пересылки (Р351) — файлы её снимка.
      attachments:
        if(message.forward, do: [], else: Enum.map(message.attachments, &attachment/1)),
      embeds: Enum.map(message.embeds, &embed/1),
      embeds_suppressed: message.embeds_suppressed,
      kind: message_kind(message.kind),
      call: call_info(message),
      release: release_info(message),
      stickers: Enum.map(message.stickers, &sticker/1),
      notification_nsfw: message.notification_nsfw,
      forward: forwarded(message),
      torrents:
        if(message.forward,
          do: [],
          else: Enum.map(message.torrents, &tracked_torrent(&1, message.attachments))
        ),
      published: message.published_at != nil,
      webhook_id: get_in(message.webhook, ["id"]) || 0,
      webhook_name: get_in(message.webhook, ["name"]) || "",
      crosspost: crosspost_info(message.crosspost),
      follow: follow_info(message),
      thread: thread_summary(message.id, message.thread),
      thread_notice: thread_notice(message),
      thread_roles_capped: message.thread_roles_capped
    }
  end

  @doc """
  Ветка глазами одного человека (Р360, `t:Kitsulan.Threads.view/0`): без чужих участников, со своим
  участием.
  """
  def thread(%{thread: t, self: self, member_count: member_count}) do
    %Kitsulan.Thread.V1.Thread{
      thread_id: t.id,
      guild_id: t.guild_id,
      parent_id: t.parent_id,
      kind: thread_kind(t.kind),
      owner_id: t.owner_id || 0,
      name: t.name,
      archived: t.archived,
      locked: t.locked,
      invitable: t.invitable,
      auto_archive_minutes: t.auto_archive_minutes,
      archived_at_ms: to_ms(t.archived_at),
      created_at_ms: to_ms(t.inserted_at),
      slowmode_ms: t.slowmode_ms,
      message_count: t.message_count,
      total_message_sent: t.total_message_sent,
      member_count: member_count,
      applied_tags: t.applied_tags,
      pinned: t.pinned,
      from_message: t.from_message,
      last_message_id: t.last_message_id,
      self_member: self && thread_member(self)
    }
  end

  @doc "Участие в ветке (Р360)."
  def thread_member(%Kitsulan.Threads.Member{} = m) do
    %Kitsulan.Thread.V1.ThreadMember{
      thread_id: m.thread_id,
      user_id: m.user_id,
      joined_at_ms: to_ms(m.joined_at),
      interacted: m.interacted,
      notify: thread_notify(m.notify),
      muted: m.muted,
      muted_until_ms: to_ms(m.muted_until)
    }
  end

  @doc """
  Участник ветки с участием в сообществе (nil — уже не участник сообщества) и карточкой (nil — учётной
  записи нет).
  """
  def thread_member_entry({member, guild_member, user}) do
    %Kitsulan.Thread.V1.ThreadMemberEntry{
      thread_member: thread_member(member),
      member: guild_member && member(guild_member),
      user: user && user(user)
    }
  end

  defp thread_kind(:public), do: :THREAD_KIND_PUBLIC
  defp thread_kind(:private), do: :THREAD_KIND_PRIVATE
  defp thread_kind(:announcement), do: :THREAD_KIND_ANNOUNCEMENT
  defp thread_kind(1), do: :THREAD_KIND_PUBLIC
  defp thread_kind(2), do: :THREAD_KIND_PRIVATE
  defp thread_kind(3), do: :THREAD_KIND_ANNOUNCEMENT

  defp thread_notify(:all), do: :THREAD_NOTIFY_ALL
  defp thread_notify(:mentions), do: :THREAD_NOTIFY_MENTIONS
  defp thread_notify(:none), do: :THREAD_NOTIFY_NONE
  defp thread_notify(_inherit), do: :THREAD_NOTIFY_UNSPECIFIED

  # Ветка, созданная из сообщения (сводка представления `message_views`): без своего участия.
  defp thread_summary(id, %{} = t) do
    %Kitsulan.Thread.V1.Thread{
      thread_id: id,
      guild_id: t["guild_id"],
      parent_id: t["parent_id"],
      kind: thread_kind(t["kind"]),
      owner_id: t["owner_id"] || 0,
      name: t["name"],
      archived: t["archived"] == true,
      locked: t["locked"] == true,
      invitable: t["invitable"] != false,
      auto_archive_minutes: t["auto_archive_minutes"],
      archived_at_ms: t["archived_at"],
      created_at_ms: t["created_at"],
      slowmode_ms: t["slowmode_ms"],
      message_count: t["message_count"],
      total_message_sent: t["total_message_sent"],
      member_count: t["member_count"],
      from_message: true,
      last_message_id: t["last_message_id"]
    }
  end

  defp thread_summary(_id, _thread), do: nil

  defp thread_notice(%{kind: kind, thread_notice: %{} = n})
       when kind in [
              :thread_created,
              :thread_member_added,
              :thread_member_removed,
              :thread_renamed
            ] do
    %Kitsulan.Message.V1.ThreadNotice{
      thread_id: n["thread_id"],
      name: n["name"] || "",
      user_id: n["user_id"] || 0
    }
  end

  defp thread_notice(_message), do: nil

  @doc "Подписка канала на новостной канал (Р359, `Kitsulan.News.view/0`)."
  def channel_follow(follow) do
    %Kitsulan.Guild.V1.ChannelFollow{
      follow_id: follow.follow_id,
      guild_id: follow.guild_id,
      channel_id: follow.channel_id,
      source_guild_id: follow.source_guild_id,
      source_channel_id: follow.source_channel_id,
      source_guild_name: follow.source_guild_name,
      source_channel_name: follow.source_channel_name,
      source_guild_icon_blake3: follow.source_guild_icon || "",
      creator_id: follow.creator_id || 0,
      created_at_ms: to_ms(follow.created_at)
    }
  end

  # Копия публикации новостного канала (Р359): источник на момент доставки.
  defp crosspost_info(%{} = c) do
    %Kitsulan.Message.V1.CrosspostInfo{
      follow_id: c["follow_id"],
      guild_id: c["guild_id"],
      channel_id: c["channel_id"],
      message_id: c["message_id"],
      guild_name: c["guild_name"] || "",
      channel_name: c["channel_name"] || "",
      guild_icon_blake3: hex_bytes(c["guild_icon"]),
      source_deleted: c["source_deleted"] == true
    }
  end

  defp crosspost_info(_), do: nil

  # «Канал подписан на новости» (Р359).
  defp follow_info(%{kind: :channel_follow, follow: %{} = f}) do
    %Kitsulan.Message.V1.ChannelFollowInfo{
      guild_id: f["guild_id"],
      channel_id: f["channel_id"],
      guild_name: f["guild_name"] || "",
      channel_name: f["channel_name"] || ""
    }
  end

  defp follow_info(_), do: nil

  defp sticker(s) do
    %Kitsulan.Message.V1.MessageSticker{
      sticker_id: s["id"],
      name: s["name"],
      animated: s["animated"] == true
    }
  end

  # Снимок пересланного (Р351); вложения — копии файлов снимка, вложения самой пересылки.
  defp forwarded(%{forward: %{} = f} = message) do
    %Kitsulan.Message.V1.ForwardedMessage{
      guild_id: f["guild_id"] || 0,
      channel_id: f["channel_id"],
      message_id: f["message_id"],
      created_at_ms: f["created_at"] || 0,
      edited_at_ms: f["edited_at"] || 0,
      content: f["content"] || "",
      mention_user_ids: f["mention_user_ids"] || [],
      mention_role_ids: f["mention_role_ids"] || [],
      attachments: Enum.map(message.attachments, &attachment/1),
      embeds: Enum.map(f["embeds"] || [], &embed/1),
      stickers: Enum.map(f["stickers"] || [], &sticker/1)
    }
  end

  defp forwarded(_message), do: nil

  # Сообщение-звонок в личном канале (Р284).
  defp message_kind(:call), do: :MESSAGE_KIND_CALL
  # Версия релиза (Р307).
  defp message_kind(:release), do: :MESSAGE_KIND_RELEASE
  defp message_kind(:channel_follow), do: :MESSAGE_KIND_CHANNEL_FOLLOW
  defp message_kind(:thread_created), do: :MESSAGE_KIND_THREAD_CREATED
  defp message_kind(:thread_member_added), do: :MESSAGE_KIND_THREAD_MEMBER_ADDED
  defp message_kind(:thread_member_removed), do: :MESSAGE_KIND_THREAD_MEMBER_REMOVED
  defp message_kind(:thread_renamed), do: :MESSAGE_KIND_THREAD_RENAMED
  defp message_kind(:member_joined), do: :MESSAGE_KIND_MEMBER_JOINED
  defp message_kind(_kind), do: :MESSAGE_KIND_UNSPECIFIED

  defp call_info(%{kind: :call} = message) do
    %Kitsulan.Message.V1.CallInfo{
      participant_ids: message.call_participant_ids,
      ended_at_ms: to_ms(message.call_ended_at)
    }
  end

  defp call_info(_message), do: nil

  defp release_info(%{kind: :release, release: %{} = r}) do
    %Kitsulan.Message.V1.ReleaseInfo{
      name: r["name"],
      version: r["version"],
      notes: r["notes"],
      seq: r["seq"],
      manifest: Base.decode16!(r["manifest"], case: :lower),
      file_count: r["file_count"],
      size_bytes: r["size"],
      namespace: r["namespace"],
      superseded: r["superseded"] == true,
      withdrawn: r["withdrawn"] == true
    }
  end

  defp release_info(_message), do: nil

  # Превью ссылки (Ш6в, `Kitsulan.Messages.Embeds`); картинка — как вложение, без имени.
  defp embed(e) do
    %Kitsulan.Message.V1.Embed{
      kind: embed_kind(e["kind"]),
      rich: e["kind"] == "rich",
      author_name: e["author_name"] || "",
      author_url: e["author_url"] || "",
      footer_text: e["footer_text"] || "",
      timestamp: e["timestamp"] || "",
      thumbnail: e["thumbnail"] && attachment(e["thumbnail"]),
      author_icon: e["author_icon"] && attachment(e["author_icon"]),
      footer_icon: e["footer_icon"] && attachment(e["footer_icon"]),
      fields:
        for(
          f <- e["fields"] || [],
          do: %Kitsulan.Message.V1.EmbedField{
            name: f["name"],
            value: f["value"],
            inline: f["inline"] == true
          }
        ),
      url: e["url"] || "",
      title: e["title"] || "",
      description: e["description"] || "",
      site_name: e["site_name"] || "",
      color: e["color"],
      image: e["image"] && attachment(e["image"])
    }
  end

  defp embed_kind("article"), do: :EMBED_KIND_ARTICLE
  defp embed_kind("image"), do: :EMBED_KIND_IMAGE
  defp embed_kind(_), do: :EMBED_KIND_LINK

  # Вложение — сведения о файле в Kitsunebi (Ш6а, `Kitsulan.Files`).
  def attachment(a) do
    %Kitsulan.Message.V1.Attachment{
      blake3: hex_bytes(a["blake3"]),
      size_bytes: a["size"] || 0,
      file_name: a["name"] || "",
      mime_type: a["mime"] || "",
      width: a["width"] || 0,
      height: a["height"] || 0,
      thumbnail_blake3: hex_bytes(a["thumbnail"]),
      thumbhash: base64_bytes(a["thumbhash"]),
      spoiler: a["spoiler"] == true,
      sensitive: a["sensitive"] == true or a["media_check"] in ["unverified", "sensitive"],
      media_check: a["media_check"] || "",
      description: a["description"] || "",
      node_until_ms: if(is_integer(a["node_until"]), do: a["node_until"] * 1000, else: 0),
      pinned_to_node: a["pinned"] == true
    }
  end

  # Чужой торрент сообщения (Р357): `.torrent`-вложение — его место среди вложений.
  defp tracked_torrent(t, attachments) do
    %Kitsulan.Message.V1.TrackedTorrent{
      info_hash: hex_bytes(t["v1"]),
      info_hash_v2: hex_bytes(t["v2"]),
      name: t["name"] || "",
      size: t["size"] || 0,
      file_count: t["files"] || 0,
      attachment_index:
        t["attachment"] && Enum.find_index(attachments, &(&1["blake3"] == t["attachment"]))
    }
  end

  defp hex_bytes(hex) when is_binary(hex) and hex != "" do
    case Base.decode16(hex, case: :lower) do
      {:ok, bytes} -> bytes
      :error -> ""
    end
  end

  defp hex_bytes(_), do: ""

  defp base64_bytes(text) when is_binary(text) and text != "" do
    case Base.decode64(text) do
      {:ok, bytes} -> bytes
      :error -> ""
    end
  end

  defp base64_bytes(_), do: ""

  # Сводка реакций; «сам» — по тому, что загружено для получателя (`reacted`).
  defp reactions(message, viewer_id) do
    mine = Map.get(message.reacted, viewer_id, [])

    Enum.zip_with(message.reaction_emojis, message.reaction_counts, fn emoji, count ->
      %Kitsulan.Message.V1.Reaction{emoji: emoji, count: count, me: emoji in mine}
    end)
  end

  defp reply_preview(nil, _replies), do: nil

  defp reply_preview(id, replies) do
    case Map.get(replies, id) do
      nil ->
        %Kitsulan.Message.V1.ReplyPreview{message_id: id, deleted: true}

      reply ->
        %Kitsulan.Message.V1.ReplyPreview{
          message_id: id,
          author_id: reply.author_id || 0,
          content_preview: String.slice(reply_text(reply), 0, 100),
          has_attachments: reply.has_file
        }
    end
  end

  # У пересылки (Р351) своего текста нет — текст снимка.
  defp reply_text(%{content: "", forward: %{"content" => content}}) when is_binary(content),
    do: content

  defp reply_text(reply), do: reply.content || ""

  def channel_state(state, guild_id) do
    %Kitsulan.Message.V1.ChannelState{
      guild_id: guild_id,
      channel_id: state.channel_id,
      pts: state.pts,
      last_message_id: state.last_message_id
    }
  end

  def read_state(view) do
    %Kitsulan.Message.V1.ReadState{
      guild_id: view.guild_id,
      channel_id: view.channel_id,
      last_read_message_id: view.last_read_message_id,
      unread_count: view.unread_count,
      mention_count: view.mention_count
    }
  end

  # --- Личные каналы ---

  def direct_group(nil), do: nil

  def direct_group(view) do
    %Kitsulan.Direct.V1.DirectGroup{
      channel_id: view.channel_id,
      owner_id: view.owner_id,
      name: view.name,
      full_history: view.full_history,
      icon_webp: view.icon_webp,
      members: Enum.map(view.members, &user/1)
    }
  end

  def direct_channel(view) do
    %Kitsulan.Direct.V1.DirectChannel{
      channel_id: view.participant.channel_id,
      peer_id: view.participant.peer_id,
      can_send: view.can_send
    }
  end

  # --- Отношения ---

  def block(block),
    do: %Kitsulan.Relationship.V1.Block{
      user_id: block.blocked_id,
      updated_at_ms: Kitsulan.Time.to_ms(block.updated_at),
      blocked: block.blocked
    }

  # --- Настройки ---

  # Перечисления настроек аккаунта: значение ядра → значение контракта.
  @status_choices %{
    default: :STATUS_CHOICE_UNSPECIFIED,
    online: :STATUS_CHOICE_ONLINE,
    idle: :STATUS_CHOICE_IDLE,
    do_not_disturb: :STATUS_CHOICE_DO_NOT_DISTURB,
    invisible: :STATUS_CHOICE_INVISIBLE
  }

  @dm_filters %{
    default: :DM_MEDIA_FILTER_UNSPECIFIED,
    show: :DM_MEDIA_FILTER_SHOW,
    blur: :DM_MEDIA_FILTER_BLUR,
    block: :DM_MEDIA_FILTER_BLOCK
  }

  @account_enums %{
    friend_dm_filter: @dm_filters,
    non_friend_dm_filter: @dm_filters,
    nsfw_display: %{
      default: :NSFW_DISPLAY_UNSPECIFIED,
      show: :NSFW_DISPLAY_SHOW,
      warn: :NSFW_DISPLAY_WARN,
      hide: :NSFW_DISPLAY_HIDE
    },
    status: @status_choices,
    status_resets_to: @status_choices,
    time_format: %{
      default: :TIME_FORMAT_UNSPECIFIED,
      twelve_hour: :TIME_FORMAT_TWELVE_HOUR,
      twenty_four_hour: :TIME_FORMAT_TWENTY_FOUR_HOUR
    },
    timestamp_format: %{
      default: :TIMESTAMP_FORMAT_UNSPECIFIED,
      iso_8601: :TIMESTAMP_FORMAT_ISO_8601,
      day_month_year: :TIMESTAMP_FORMAT_DAY_MONTH_YEAR,
      month_day_year: :TIMESTAMP_FORMAT_MONTH_DAY_YEAR
    },
    render_spoilers: %{
      default: :SPOILER_REVEAL_UNSPECIFIED,
      always: :SPOILER_REVEAL_ALWAYS,
      on_click: :SPOILER_REVEAL_ON_CLICK,
      if_moderator: :SPOILER_REVEAL_IF_MODERATOR
    },
    animate_stickers: %{
      default: :STICKER_ANIMATION_UNSPECIFIED,
      always: :STICKER_ANIMATION_ALWAYS,
      on_interaction: :STICKER_ANIMATION_ON_INTERACTION,
      never: :STICKER_ANIMATION_NEVER
    }
  }

  @folder_keys [:folder_id, :name, :color, :icon, :icon_when_collapsed, :guild_ids]

  @doc """
  Изменения настроек аккаунта из запроса: `%{поле => значение}` только
  заданных полей. Незнакомое значение перечисления — `:unknown`, его отвергнет
  проверка.
  """
  def user_settings_changes(%Kitsulan.Settings.V1.SetUserSettingsRequest{} = request) do
    Enum.reduce(AccountFields.settable_names(), %{}, fn name, changes ->
      case Map.fetch!(request, name) do
        nil -> changes
        value -> Map.put(changes, name, account_change(name, value))
      end
    end)
  end

  defp account_change(name, value) when is_map_key(@account_enums, name),
    do: from_proto(Map.fetch!(@account_enums, name), value) || :unknown

  defp account_change(:guild_folders, list),
    do: Enum.map(list.folders, &(&1 |> Map.from_struct() |> Map.take(@folder_keys)))

  defp account_change(key, list) when key in [:restricted_guilds, :bot_restricted_guilds],
    do: list.guild_ids

  defp account_change(:trusted_domains, list), do: list.domains

  defp account_change(:custom_status, status),
    do: %{text: status.text, emoji: status.emoji, expires_at_ms: status.expires_at_ms}

  defp account_change(_name, value), do: value

  def user_settings(setting) do
    base = %Kitsulan.Settings.V1.UserSettings{
      updated_at_ms: Kitsulan.Time.to_ms(setting.updated_at),
      client_preferences: setting.preferences,
      client_preferences_version: setting.preferences_version
    }

    setting.fields
    |> AccountFields.values()
    |> Enum.reduce(base, fn {name, value}, acc ->
      Map.put(acc, name, account_value(name, value))
    end)
  end

  defp account_value(name, value) when is_map_key(@account_enums, name),
    do: Map.fetch!(Map.fetch!(@account_enums, name), value)

  defp account_value(:guild_folders, folders),
    do: %Kitsulan.Settings.V1.GuildFolderList{
      folders: Enum.map(folders, &struct(Kitsulan.Settings.V1.GuildFolder, &1))
    }

  defp account_value(key, ids) when key in [:restricted_guilds, :bot_restricted_guilds],
    do: %Kitsulan.Settings.V1.RestrictedGuilds{guild_ids: ids}

  defp account_value(:trusted_domains, domains),
    do: %Kitsulan.Settings.V1.DomainList{domains: domains}

  defp account_value(:custom_status, status), do: custom_status(status)

  defp account_value(_name, value), do: value

  @doc "Статус-текст (Р293); погасший и убранный — `nil`: ядро его не отдаёт."
  def custom_status(status) do
    case Kitsulan.Settings.CustomStatus.live(status) do
      nil ->
        nil

      status ->
        %Kitsulan.Settings.V1.CustomStatus{
          text: status.text,
          emoji: status.emoji,
          expires_at_ms: status.expires_at_ms
        }
    end
  end

  def notification_settings(setting) do
    %Kitsulan.Settings.V1.NotificationSettings{
      guild_id: setting.guild_id || 0,
      channel_id: setting.channel_id || 0,
      hide_new_posts: setting.hide_new_posts,
      unread_badges: Map.fetch!(@notification_levels, setting.unread_badges),
      level: Map.fetch!(@notification_levels, setting.level),
      muted: setting.muted,
      muted_until_ms: Kitsulan.Time.to_ms(setting.muted_until),
      updated_at_ms: Kitsulan.Time.to_ms(setting.updated_at),
      suppress_everyone: setting.suppress_everyone,
      suppress_roles: setting.suppress_roles,
      hide_unread_badge: setting.hide_unread_badge,
      hide_muted_channels: setting.hide_muted_channels,
      collapsed: setting.collapsed
    }
  end

  defp from_proto(map, value),
    do: Enum.find_value(map, fn {atom, proto} -> if proto == value, do: atom end)

  @doc "Короткая ссылка (Р340): свой путь или чужой адрес — `oneof target`."
  def short_link(%Kitsulan.ShortLinks.ShortLink{} = link) do
    %Kitsulan.Link.V1.ShortLink{
      code: link.code,
      target: if(link.external, do: {:url, link.target}, else: {:path, link.target}),
      author_id: link.author_id,
      created_at_ms: to_ms(link.inserted_at),
      expires_at_ms: to_ms(link.expires_at)
    }
  end

  def to_ms(nil), do: 0
  def to_ms(%DateTime{} = at), do: DateTime.to_unix(at, :millisecond)
end
