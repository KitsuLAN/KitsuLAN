defmodule Kitsulan.Admin do
  @moduledoc """
  Администрирование сервера (Ш9а, Р125, Р12, Р149, Р152, Р154). Одни и те же функции зовут команды
  Connect (`InstanceService`, администратору) и CLI на сервере (`Kitsulan.AdminCLI`); кто действует —
  `Kitsulan.Audit.actor()`. Каждое изменение пишется в журнал инстанса в той же транзакции.
  """

  import Ecto.Query

  alias Kitsulan.{Audit, Error, Identity, Instance, Repo}
  alias Kitsulan.Guilds.{Channel, Guild, Member}
  alias Kitsulan.Identity.{Credential, Device, User, Username}
  alias Kitsulan.Instance.Settings

  # Веток в карточке сообщества (Р360).
  @guild_threads 100

  @admin_flag Bitwise.bsl(1, 2)
  @max_limit 500

  @typedoc "Человек глазами администратора."
  @type user_view :: %{
          user: User.t(),
          admin: boolean(),
          deactivated_at: DateTime.t() | nil,
          created_at: DateTime.t() | nil,
          last_seen_at: DateTime.t() | nil,
          devices: non_neg_integer(),
          totp: boolean()
        }

  # --- Люди ---

  @doc "Люди сервера по началу имени, страницами по id."
  @spec list_users(String.t(), non_neg_integer(), non_neg_integer()) :: [user_view()]
  def list_users(query, limit, after_id) do
    limit = if limit == 0, do: 100, else: min(limit, @max_limit)
    prefix = String.downcase(String.trim(query)) <> "%"

    users =
      Repo.all(
        from u in User,
          where: u.id > ^after_id,
          where:
            ^(query == "") or like(u.username, ^prefix) or
              like(fragment("lower(?)", u.display_name), ^prefix),
          order_by: u.id,
          limit: ^limit
      )

    views(users)
  end

  @doc "Человек по имени пользователя или id (для CLI)."
  @spec find_user(String.t()) :: User.t() | nil
  def find_user(name_or_id) do
    case Integer.parse(name_or_id) do
      {id, ""} -> Repo.get(User, id)
      _ -> Repo.get_by(User, username: Username.normalize(name_or_id))
    end
  end

  @doc """
  Человек для панели администратора (Р298): вид, действующие устройства (свежие первыми) и
  сообщества, где он состоит, — по имени.
  """
  @spec person(non_neg_integer()) ::
          {:ok, %{view: user_view(), devices: [Device.t()], guilds: [map()]}}
          | {:error, Error.t()}
  def person(user_id) do
    with {:ok, user} <- fetch(user_id) do
      {:ok, %{view: view(user), devices: Identity.list_devices(user), guilds: guilds_of(user_id)}}
    end
  end

  defp guilds_of(user_id) do
    Repo.all(
      from m in Member.of_user(user_id),
        join: g in Guild,
        on: g.id == m.guild_id,
        order_by: g.name,
        select: %{id: g.id, name: g.name, owner: g.owner_id == ^user_id, joined_at: m.joined_at}
    )
  end

  @doc "Вид одного человека."
  @spec view(User.t()) :: user_view()
  def view(user), do: hd(views([user]))

  defp views([]), do: []

  defp views(users) do
    ids = Enum.map(users, & &1.id)

    devices =
      Repo.all(
        from d in Device,
          where: d.user_id in ^ids and is_nil(d.revoked_at),
          group_by: d.user_id,
          select: {d.user_id, count(d.id), max(d.last_seen_at)}
      )
      |> Map.new(fn {id, count, seen} -> {id, {count, seen}} end)

    totp =
      MapSet.new(
        Repo.all(
          from c in Credential, where: c.user_id in ^ids and c.kind == :totp, select: c.user_id
        )
      )

    for user <- users do
      {count, seen} = Map.get(devices, user.id, {0, nil})

      %{
        user: user,
        admin: Identity.admin?(user),
        deactivated_at: user.deactivated_at,
        created_at: user.inserted_at,
        last_seen_at: seen,
        devices: count,
        totp: MapSet.member?(totp, user.id)
      }
    end
  end

  @doc """
  Отключить учётную запись (Р125): вход и восстановление закрыты, сессии и сокеты оборваны, данные и
  участие в сообществах остаются (П3). Себя — нельзя.
  """
  @spec deactivate(Audit.actor(), non_neg_integer(), String.t()) ::
          {:ok, user_view()} | {:error, Error.t()}
  def deactivate(actor, user_id, reason) do
    with {:ok, user} <- fetch(user_id),
         :ok <- not_self(actor, user_id, "себя отключить нельзя") do
      if user.deactivated_at do
        {:ok, view(user)}
      else
        now = DateTime.utc_now()

        Repo.transaction(fn ->
          Repo.update_all(from(u in User, where: u.id == ^user_id), set: [deactivated_at: now])

          Audit.instance!(actor, %{
            kind: "user.deactivate",
            target_kind: "user",
            target_id: user_id,
            reason: reason,
            changes: %{"deactivated" => [false, true]}
          })
        end)

        Identity.close_sessions(user_id)
        Identity.user_changed(user_id)
        {:ok, view(%{user | deactivated_at: now})}
      end
    end
  end

  @doc "Включить снова: человек входит, как прежде."
  @spec reactivate(Audit.actor(), non_neg_integer(), String.t()) ::
          {:ok, user_view()} | {:error, Error.t()}
  def reactivate(actor, user_id, reason) do
    with {:ok, user} <- fetch(user_id) do
      if is_nil(user.deactivated_at) do
        {:ok, view(user)}
      else
        Repo.transaction(fn ->
          Repo.update_all(from(u in User, where: u.id == ^user_id), set: [deactivated_at: nil])

          Audit.instance!(actor, %{
            kind: "user.reactivate",
            target_kind: "user",
            target_id: user_id,
            reason: reason,
            changes: %{"deactivated" => [true, false]}
          })
        end)

        Identity.user_changed(user_id)
        {:ok, view(%{user | deactivated_at: nil})}
      end
    end
  end

  @doc "Закрыть все сессии человека: войти можно снова. Сколько закрыто."
  @spec close_sessions(Audit.actor(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, Error.t()}
  def close_sessions(actor, user_id) do
    with {:ok, _user} <- fetch(user_id) do
      Audit.instance!(actor, %{
        kind: "user.sessions_close",
        target_kind: "user",
        target_id: user_id
      })

      {:ok, Identity.close_sessions(user_id)}
    end
  end

  @doc """
  Сбросить доступ (Р12, П2): все сессии закрыты, выдан одноразовый код восстановления на сутки —
  администратор передаёт его человеку, тот вводит его во «восстановлении по коду» с новым паролем.
  Выключено настройкой `admin_recovery` — отказ.
  """
  @spec reset_access(Audit.actor(), non_neg_integer()) :: {:ok, String.t()} | {:error, Error.t()}
  def reset_access(actor, user_id) do
    with {:ok, user} <- fetch(user_id),
         :ok <- human(user),
         :ok <-
           if(Instance.settings().admin_recovery,
             do: :ok,
             else:
               {:error, Error.new(:permission_denied, "сброс доступа администратором выключен")}
           ) do
      {:ok, code} =
        Repo.transaction(fn ->
          code = Identity.issue_admin_recovery_code(Repo, user_id)

          Audit.instance!(actor, %{
            kind: "user.access_reset",
            target_kind: "user",
            target_id: user_id
          })

          code
        end)

      Identity.close_sessions(user_id)
      {:ok, code}
    end
  end

  @doc "Выдать или снять администратора сервера. Последнего администратора снять нельзя."
  @spec set_admin(Audit.actor(), non_neg_integer(), boolean()) ::
          {:ok, user_view()} | {:error, Error.t()}
  def set_admin(actor, user_id, admin?) do
    with {:ok, user} <- fetch(user_id),
         :ok <- human(user),
         :ok <- keep_an_admin(user, admin?) do
      if Identity.admin?(user) == admin? do
        {:ok, view(user)}
      else
        flags =
          if admin?,
            do: Bitwise.bor(user.flags, @admin_flag),
            else: Bitwise.band(user.flags, Bitwise.bnot(@admin_flag))

        Repo.transaction(fn ->
          Repo.update_all(from(u in User, where: u.id == ^user_id), set: [flags: flags])

          Audit.instance!(actor, %{
            kind: if(admin?, do: "user.admin_grant", else: "user.admin_revoke"),
            target_kind: "user",
            target_id: user_id,
            changes: %{"admin" => [not admin?, admin?]}
          })
        end)

        Identity.user_changed(user_id)
        {:ok, view(%{user | flags: flags})}
      end
    end
  end

  defp keep_an_admin(user, false) do
    admins =
      Repo.aggregate(
        from(u in User,
          # Удаляющий учётную запись (Р287) — уже не в счёт: через срок его не будет.
          where:
            fragment("? & ? <> 0", u.flags, ^@admin_flag) and is_nil(u.deactivated_at) and
              is_nil(u.deletion_at) and is_nil(u.self_disabled_at)
        ),
        :count
      )

    if Identity.admin?(user) and admins <= 1,
      do: {:error, Error.invalid("user_id", "это последний администратор сервера")},
      else: :ok
  end

  defp keep_an_admin(_user, true), do: :ok

  # --- Сообщества ---

  @typedoc "Сообщество глазами администратора: владелец, сколько участников и каналов (без категорий)."
  @type guild_view :: %{
          guild: Guild.t(),
          owner: User.t() | nil,
          members: non_neg_integer(),
          channels: non_neg_integer()
        }

  @doc """
  Сообщества сервера (Р298) по началу имени или по id, страницами по id. Удалённые, но ещё не
  убранные (`Guild.deleted_at`) — тоже: панель их помечает.
  """
  @spec list_guilds(String.t(), non_neg_integer(), non_neg_integer()) :: [guild_view()]
  def list_guilds(query, limit, after_id) do
    limit = if limit == 0, do: 100, else: min(limit, @max_limit)
    query = String.trim(query)
    prefix = String.downcase(query) <> "%"
    by_name = dynamic([g], like(fragment("lower(?)", g.name), ^prefix))

    matches =
      case {query, Integer.parse(query)} do
        {"", _} -> dynamic(true)
        {_, {id, ""}} -> dynamic([g], g.id == ^id or ^by_name)
        _ -> by_name
      end

    Repo.all(
      from g in Guild,
        where: g.id > ^after_id,
        where: ^matches,
        order_by: g.id,
        limit: ^limit
    )
    |> guild_views()
  end

  @doc """
  Карточка сообщества для панели (Р298): вид, каналы (категории — тоже, по месту) и наследники
  владения (Р288) по очереди.
  """
  @spec guild(non_neg_integer()) ::
          {:ok,
           %{
             view: guild_view(),
             channels: [Channel.t()],
             heirs: [User.t()],
             threads: [Kitsulan.Threads.Thread.t()]
           }}
          | {:error, Error.t()}
  def guild(guild_id) do
    case Repo.get(Guild, guild_id) do
      nil ->
        {:error, Error.new(:not_found, "нет такого сообщества")}

      guild ->
        channels =
          Repo.all(
            from c in Channel,
              where: c.guild_id == ^guild_id and is_nil(c.deleted_at),
              order_by: [c.position, c.id]
          )

        heirs = Repo.all(from u in User, where: u.id in ^guild.heir_ids) |> Map.new(&{&1.id, &1})

        # Ветки (Р360) — последние, с архивными; удалённые — нет.
        threads =
          Repo.all(
            from t in Kitsulan.Threads.Thread,
              where: t.guild_id == ^guild_id and is_nil(t.deleted_at),
              order_by: [desc: t.id],
              limit: @guild_threads
          )

        {:ok,
         %{
           view: hd(guild_views([guild])),
           channels: channels,
           heirs: for(id <- guild.heir_ids, heirs[id], do: heirs[id]),
           threads: threads
         }}
    end
  end

  @doc """
  Вложения каналов (Р300): `%{канал => %{files, bytes}}` — сколько файлов в сообщениях канала и их
  объём; тот же файл в двух сообщениях — дважды. Считает ядро: оно знает канал каждого вложения, узлу
  каналы не нужны. Канал без вложений — нет в ответе.
  """
  @spec channel_files([non_neg_integer()]) :: %{
          non_neg_integer() => %{files: non_neg_integer(), bytes: non_neg_integer()}
        }
  def channel_files([]), do: %{}

  def channel_files(channel_ids) do
    Repo.all(
      from a in "message_attachments",
        where: a.channel_id in ^channel_ids,
        group_by: a.channel_id,
        select: {a.channel_id, count(), type(sum(a.size), :integer)}
    )
    |> Map.new(fn {channel_id, files, bytes} -> {channel_id, %{files: files, bytes: bytes}} end)
  end

  @doc "Участники сообщества страницами по id человека."
  @spec guild_members(non_neg_integer(), non_neg_integer(), non_neg_integer()) :: [
          %{user: User.t(), nickname: String.t(), joined_at: DateTime.t()}
        ]
  def guild_members(guild_id, limit, after_id) do
    Repo.all(
      from m in Member,
        join: u in User,
        on: u.id == m.user_id,
        where: m.guild_id == ^guild_id and m.user_id > ^after_id,
        order_by: m.user_id,
        limit: ^min(limit, @max_limit),
        select: %{user: u, nickname: m.nickname, joined_at: m.joined_at}
    )
  end

  defp guild_views([]), do: []

  defp guild_views(guilds) do
    ids = Enum.map(guilds, & &1.id)

    members =
      Repo.all(
        from m in Member,
          where: m.guild_id in ^ids,
          group_by: m.guild_id,
          select: {m.guild_id, count()}
      )
      |> Map.new()

    channels =
      Repo.all(
        from c in Channel,
          where: c.guild_id in ^ids and is_nil(c.deleted_at) and c.kind != :category,
          group_by: c.guild_id,
          select: {c.guild_id, count()}
      )
      |> Map.new()

    owners = users_by_id(Enum.map(guilds, & &1.owner_id))

    for guild <- guilds do
      %{
        guild: guild,
        owner: owners[guild.owner_id],
        members: Map.get(members, guild.id, 0),
        channels: Map.get(channels, guild.id, 0)
      }
    end
  end

  defp users_by_id(ids),
    do: Repo.all(from u in User, where: u.id in ^Enum.uniq(ids)) |> Map.new(&{&1.id, &1})

  # --- Журнал ---

  @doc """
  Журнал для панели (Р298): записи `Kitsulan.Audit.entries/2` и люди — кто действовал (`actor`) и
  над кем, если цель — человек (`target_user`); сервер и CLI — `nil`.
  """
  @spec journal(Audit.scope(), keyword()) :: [map()]
  def journal(scope, opts) do
    entries = Audit.entries(scope, opts)

    users =
      users_by_id(
        for entry <- entries,
            id <- [entry.actor_id, entry.target_kind == "user" and entry.target_id],
            is_integer(id),
            do: id
      )

    for entry <- entries do
      target = if entry.target_kind == "user", do: users[entry.target_id]
      Map.merge(entry, %{actor: users[entry.actor_id], target_user: target})
    end
  end

  # --- Настройки администрирования ---

  @mib 1024 * 1024
  @tib 1024 * 1024 * @mib

  @settings %{
    "device_ttl_days" => {:device_ttl_days, :days_or_zero},
    "audit_log_days" => {:audit_log_days, :days},
    "admin_recovery" => {:admin_recovery, :boolean},
    "directory_applications_paused" => {:directory_applications_paused, :boolean},
    "admin_totp_required" => {:admin_totp_required, :boolean},
    "max_attachment_bytes" => {:max_attachment_bytes, {:bytes, @mib, @tib}},
    "large_attachment_bytes" => {:large_attachment_bytes, {:bytes, @mib, @tib}},
    "large_quota_user_bytes" => {:large_quota_user_bytes, {:bytes, @mib, 1024 * @tib}},
    "large_quota_guild_bytes" => {:large_quota_guild_bytes, {:bytes, @mib, 1024 * @tib}},
    "link_previews" => {:link_previews, :boolean},
    "public_files" => {:public_files, :boolean},
    "external_short_links" => {:external_short_links, :boolean},
    "torrent_tracker" => {:torrent_tracker, :boolean},
    "max_voice_bitrate" => {:max_voice_bitrate, {:int, 8_000, 510_000, "бит/с"}},
    "max_broadcasts" => {:max_broadcasts, {:int, 0, 100_000, "эфиров, 0 — без предела"}},
    "max_broadcast_viewers" =>
      {:max_broadcast_viewers, {:int, 0, 100_000, "зрителей, 0 — без предела"}},
    "max_voice_participants" =>
      {:max_voice_participants, {:int, 0, 100_000, "подключений, 0 — без предела"}},
    "max_screen_share_height" => {:max_screen_share_height, {:one_of, [720, 1080, 1440, 2160]}},
    "max_screen_share_fps" => {:max_screen_share_fps, {:one_of, [15, 30, 60, 120]}},
    "max_screen_share_bitrate" =>
      {:max_screen_share_bitrate, {:int, 1_000_000, 50_000_000, "бит/с"}},
    "max_camera_height" => {:max_camera_height, {:one_of, [480, 720, 1080]}},
    "report_retention_days" => {:report_retention_days, :days},
    "rules_url" => {:rules_url, :url_or_empty}
  }

  @doc """
  Удалить ветку сообщества (Р360) — из панели, без прав сообщества: сообщения и файлы стирает уборка; в
  журнал инстанса.
  """
  @spec delete_thread(Audit.actor(), non_neg_integer(), non_neg_integer()) ::
          :ok | {:error, Error.t()}
  def delete_thread(actor, guild_id, thread_id) do
    with {:ok, :ok} <- Kitsulan.Threads.admin_delete(thread_id) do
      Audit.instance!(actor, %{
        kind: "thread.delete",
        target_kind: "guild",
        target_id: guild_id,
        changes: %{"thread" => [Integer.to_string(thread_id), nil]}
      })

      :ok
    end
  end

  @doc """
  Снять релиз сообщества с публикации (Р307) — из панели: отзывающий указатель, файлы всех версий
  уходят с узла; в журнал инстанса.
  """
  @spec withdraw_release(Audit.actor(), non_neg_integer(), String.t()) ::
          {:ok, non_neg_integer()} | {:error, Error.t()}
  def withdraw_release(actor, guild_id, name) do
    with {:ok, pts} <- Kitsulan.Releases.withdraw_by_admin(guild_id, name) do
      Audit.instance!(actor, %{
        kind: "release.withdraw",
        target_kind: "guild",
        target_id: guild_id,
        changes: %{"release" => [name, nil]}
      })

      {:ok, pts}
    end
  end

  @doc """
  Настройки администрирования: срок устройств (Р152), журнала (Р149), сброс доступа (Р12), код из
  приложения администратору обязательно (П12); файлы (Р299) — предел вложения и с какого размера оно
  большое, квоты больших файлов человека и сообщества (байты), превью ссылок; публичные файлы — каналы
  «Релизы» (Р307); короткие ссылки на чужие сайты (Р340); потолки голоса и видео (Р323) — битрейт
  звука и людей в голосе, высота, частота кадров и битрейт показа экрана, высота камеры; жалобы (Р365) —
  сколько дней хранить решённые и адрес правил инстанса для форм.
  """
  @spec settings() :: %{String.t() => term()}
  def settings do
    current = Instance.settings()
    Map.new(@settings, fn {name, {field, _}} -> {name, Map.fetch!(current, field)} end)
  end

  @doc "Изменить одну настройку администрирования; значение — строкой (из CLI)."
  @spec set_setting(Audit.actor(), String.t(), String.t()) :: {:ok, term()} | {:error, Error.t()}
  def set_setting(actor, name, raw) do
    with {:ok, {field, kind}} <- Map.fetch(@settings, name) |> known(name),
         {:ok, value} <- parse(kind, raw, name),
         current = Instance.settings(),
         :ok <- consistent(field, value, current) do
      before = Map.fetch!(current, field)

      Repo.transaction(fn ->
        Repo.update_all(from(s in Settings, where: s.id == 1), set: [{field, value}])

        Audit.instance!(actor, %{
          kind: "instance.settings",
          target_kind: "setting",
          changes: %{name => [before, value]}
        })
      end)

      Instance.settings_changed()
      {:ok, value}
    end
  end

  defp known({:ok, spec}, _name), do: {:ok, spec}

  defp known(:error, name),
    do:
      {:error,
       Error.invalid(
         "name",
         "нет такой настройки: #{name}; есть #{Enum.join(Map.keys(@settings), ", ")}"
       )}

  defp parse(:boolean, raw, _name) when raw in ["true", "on", "yes", "1"], do: {:ok, true}
  defp parse(:boolean, raw, _name) when raw in ["false", "off", "no", "0"], do: {:ok, false}
  defp parse(:boolean, _raw, name), do: {:error, Error.invalid(name, "on или off")}

  defp parse({:bytes, min, max}, raw, name) do
    case Integer.parse(raw) do
      {bytes, ""} when bytes >= min and bytes <= max -> {:ok, bytes}
      _ -> {:error, Error.invalid(name, "число байтов от #{min} до #{max}")}
    end
  end

  defp parse({:int, min, max, unit}, raw, name) do
    case Integer.parse(raw) do
      {value, ""} when value >= min and value <= max -> {:ok, value}
      _ -> {:error, Error.invalid(name, "число от #{min} до #{max} (#{unit})")}
    end
  end

  defp parse({:one_of, values}, raw, name) do
    case Integer.parse(raw) do
      {value, ""} ->
        if value in values,
          do: {:ok, value},
          else: {:error, Error.invalid(name, "одно из: #{Enum.join(values, ", ")}")}

      _ ->
        {:error, Error.invalid(name, "одно из: #{Enum.join(values, ", ")}")}
    end
  end

  # Адрес страницы для людей: http(s) с именем сервера; пусто — нет.
  defp parse(:url_or_empty, "", _name), do: {:ok, ""}

  defp parse(:url_or_empty, raw, name) do
    case URI.new(raw) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) and host != "" and
             byte_size(raw) <= 512 ->
        {:ok, raw}

      _ ->
        {:error, Error.invalid(name, "адрес http(s)://… до 512 байт или пусто")}
    end
  end

  defp parse(kind, raw, name) when kind in [:days, :days_or_zero] do
    min = if kind == :days_or_zero, do: 0, else: 1

    case Integer.parse(raw) do
      {days, ""} when days >= min and days <= 3650 -> {:ok, days}
      _ -> {:error, Error.invalid(name, "число дней от #{min} до 3650")}
    end
  end

  # Большое вложение — не больше предельного: иначе большим не станет ни одно.
  defp consistent(:large_attachment_bytes, large, settings)
       when large > settings.max_attachment_bytes,
       do:
         {:error,
          Error.invalid(
            "large_attachment_bytes",
            "не больше предела вложения (max_attachment_bytes)"
          )}

  defp consistent(:max_attachment_bytes, max, settings)
       when max < settings.large_attachment_bytes,
       do:
         {:error,
          Error.invalid(
            "max_attachment_bytes",
            "не меньше размера большого вложения (large_attachment_bytes)"
          )}

  defp consistent(_field, _value, _settings), do: :ok

  defp human(user) do
    if Bitwise.band(user.flags, 2) == 0,
      do: :ok,
      else: {:error, Error.new(:permission_denied, "Недоступно для бота")}
  end

  defp fetch(user_id) do
    case Repo.get(User, user_id) do
      nil -> {:error, Error.new(:not_found, "нет такого человека")}
      user -> {:ok, user}
    end
  end

  defp not_self({source, user_id}, user_id, message) when source in [:rpc, :panel],
    do: {:error, Error.invalid("user_id", message)}

  defp not_self(_actor, _user_id, _message), do: :ok

  # --- Состояние ---

  @doc """
  Состояние сервера для администратора: версия, база, счётчики, подключённые службы. Без секретов и
  личных данных — его же кладёт `support_bundle/0`.
  """
  @spec status() :: map()
  def status do
    count = fn query -> Repo.aggregate(query, :count) end

    %{
      version: version(),
      users: count.(User),
      deactivated_users: count.(from(u in User, where: not is_nil(u.deactivated_at))),
      admins: count.(from(u in User, where: fragment("? & ? <> 0", u.flags, ^@admin_flag))),
      active_devices: count.(from(d in Device, where: is_nil(d.revoked_at))),
      guilds: count.(from(g in "guilds", where: is_nil(g.deleted_at))),
      files: Kitsulan.Files.url() != nil,
      voice: Kitsulan.Voice.enabled?(),
      settings: settings(),
      registration: Instance.settings().registration_mode,
      # Состояние сервера (Р296, Р297): часы с ответом каждого источника, диск, бэкап.
      health: Kitsulan.Health.report()
    }
  end

  @doc "Отчёт для поддержки: состояние и последние записи журнала без причин и id людей."
  @spec support_bundle() :: map()
  def support_bundle do
    %{
      status: status(),
      audit:
        for entry <- Audit.instance_entries(50) do
          Map.take(entry, [:kind, :target_kind, :source, :inserted_at])
        end,
      otp_release: to_string(:erlang.system_info(:otp_release)),
      elixir: System.version()
    }
  end

  defp version, do: Kitsulan.BuildInfo.info()
end
