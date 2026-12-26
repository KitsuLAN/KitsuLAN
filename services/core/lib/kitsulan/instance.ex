defmodule Kitsulan.Instance do
  @moduledoc """
  Инстанс: настройки, режим регистрации, приглашения на инстанс, сведения
  для клиента до входа (контракт — instance.v1).

  Ключ инстанса — `Kitsulan.Instance.Key`, код первоначальной настройки —
  `Kitsulan.Instance.SetupCode`. Регистрацию по правилам инстанса и саму
  настройку собирает `Kitsulan.Registration`.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Kitsulan.{Audit, Error, Files, Repo, Secret, Snowflake}
  alias Kitsulan.Files.ImageFields
  alias Kitsulan.Instance.{Invite, Key, Settings}

  @default_name "KitsuLAN"
  # Р28: по умолчанию — по приглашению.
  @default_registration :invite_only

  @protocol_versions {1, 1}

  # Визитка (Р291): значок и фон экрана входа; размеры не нужны.
  @images [icon_blake3: nil, background_blake3: nil]
  @image_keys ImageFields.keys(@images)

  # Пределы инстанса, которые клиент проверяет до отправки
  # (instance.v1.InstanceLimits). Размеры вложений — настройки инстанса (Р219, Р299): по умолчанию
  # до 4 ГиБ, больше 50 МиБ — большое (по частям и с торрентом, Р202); их меняет администратор.
  @limits %{
    max_message_length: 4_000,
    max_attachments_per_message: 10,
    max_guilds_per_user: 100,
    presence_full_guild_limit: 250,
    # Аватар или баннер профиля (30.11): анимированный GIF бывает тяжёлым.
    max_profile_image_bytes: 10 * 1024 * 1024
  }

  def group_dm_limit, do: Application.fetch_env!(:kitsulan, :group_dm_limit)

  @doc "Пределы инстанса (`InstanceLimits`); размеры вложений — из настроек."
  @spec limits(Settings.t()) :: map()
  def limits(settings \\ settings()) do
    Map.merge(@limits, %{
      presence_full_guild_limit: presence_full_guild_limit(),
      max_group_dm_members: group_dm_limit(),
      max_saved_media: settings.max_saved_media,
      max_bookmarks: settings.max_bookmarks,
      max_attachment_bytes: settings.max_attachment_bytes,
      large_attachment_bytes: settings.large_attachment_bytes,
      max_voice_bitrate: settings.max_voice_bitrate,
      max_screen_share_height: settings.max_screen_share_height,
      max_screen_share_fps: settings.max_screen_share_fps,
      max_screen_share_bitrate: settings.max_screen_share_bitrate,
      max_camera_height: settings.max_camera_height
    })
  end

  @doc """
  До скольких участников присутствие гильдии рассылается всем её сессиям;
  больше — только наблюдающим (`WatchPresence`).
  """
  @spec presence_full_guild_limit() :: pos_integer()
  def presence_full_guild_limit do
    Application.get_env(:kitsulan, :presence_full_guild_limit, @limits.presence_full_guild_limit)
  end

  @settings_key {:instance, :settings}

  @doc "Настройки; строка создаётся при первом обращении. Из кеша (Р311), сброс — `settings_changed/0`."
  @spec settings() :: Settings.t()
  def settings do
    {:ok, settings} = Kitsulan.Cache.fetch(@settings_key, fn -> {:ok, load_settings()} end)
    settings
  end

  @doc "Настройки записаны — сбросить кеш; звать после фиксации транзакции."
  @spec settings_changed() :: :ok
  def settings_changed, do: Kitsulan.Cache.invalidate(@settings_key)

  # Только для первой вставки. При перезапуске настройки администратора сохраняются.
  @doc false
  def initial_settings("standard"),
    do: %Settings{id: 1, name: @default_name, registration_mode: @default_registration}

  def initial_settings("alpha") do
    mib = 1024 * 1024

    %{
      initial_settings("standard")
      | max_attachment_bytes: 256 * mib,
        large_attachment_bytes: 16 * mib,
        large_quota_user_bytes: 2048 * mib,
        large_quota_guild_bytes: 16384 * mib,
        max_screen_share_bitrate: 4_000_000,
        max_screen_share_fps: 30,
        max_broadcasts: 1,
        max_broadcast_viewers: 10
    }
  end

  defp load_settings do
    Repo.get(Settings, 1) ||
      (
        Repo.insert!(
          initial_settings(Application.get_env(:kitsulan, :resource_profile, "standard")),
          on_conflict: :nothing
        )

        Repo.get!(Settings, 1)
      )
  end

  @doc """
  Трекер сообщества включён (Р357): торренты сообщений сводит узел файлов
  (`Kitsulan.Messages.Torrents`). Без узла файлов трекера нет.
  """
  @spec torrent_tracker?() :: boolean()
  def torrent_tracker?, do: settings().torrent_tracker and Kitsulan.Files.url() != nil

  @spec setup_required?(Settings.t()) :: boolean()
  def setup_required?(%Settings{setup_completed_at: at} \\ settings()), do: is_nil(at)

  @doc "Сведения для `GetInstanceInfo` и `Hello`."
  @spec info() :: map()
  def info do
    settings = settings()
    {min_version, max_version} = @protocol_versions

    %{
      public_key: Key.public_key(),
      mldsa44_public_key: Key.mldsa44_public_key(),
      key_binding: Key.binding(),
      name: settings.name,
      description: settings.description,
      icon_blake3: settings.icon_blake3,
      background_blake3: settings.background_blake3,
      registration: settings.registration_mode,
      limits: limits(settings),
      min_protocol_version: min_version,
      max_protocol_version: max_version,
      server_time_ms: System.os_time(:millisecond),
      setup_required: setup_required?(settings),
      static_url: Application.get_env(:kitsulan, :static_url, ""),
      files_url: Kitsulan.Files.url() || "",
      voice: Kitsulan.Voice.enabled?(),
      voice_nodes: Kitsulan.Voice.Nodes.public_list(),
      public_files: settings.public_files and Kitsulan.Files.url() != nil,
      external_short_links: settings.external_short_links
    }
  end

  @doc """
  Имя, описание, значок и фон (Р291), режим регистрации и срок журнала; незаданное не меняется.
  Картинка — BLAKE3 загруженного файла, пустая строка — убрать; ссылка ставится до транзакции,
  заменённая картинка отпускается в ней (`Kitsulan.Files.ImageFields`). Изменённое — в журнал
  инстанса (Р149, П6) «было → стало», картинки — hex.
  """
  @spec update_settings(Audit.actor(), map()) :: {:ok, Settings.t()} | {:error, Error.t()}
  def update_settings(actor, attrs) do
    with {:ok, changes} <- check_settings(Map.drop(attrs, @image_keys)),
         {:ok, refs, attrs} <- ImageFields.ref(@images, attrs) do
      changes = changes ++ ImageFields.changes(@images, attrs)

      # Строка настроек создаётся при первом обращении — до замка.
      settings()

      Repo.transaction(fn ->
        # Строка под замком: две правки картинок не отпустят одну и ту же дважды.
        current = Repo.one!(from s in Settings, where: s.id == 1, lock: "FOR UPDATE")

        diff =
          for {field, value} <- changes, Map.fetch!(current, field) != value, into: %{} do
            {Atom.to_string(field),
             [audit_value(field, Map.fetch!(current, field)), audit_value(field, value)]}
          end

        updated = current |> Ecto.Changeset.change(changes) |> Repo.update!()
        Files.release_profile_images!(ImageFields.released(@images, current, attrs))

        if diff != %{},
          do:
            Audit.instance!(actor, %{
              kind: "instance.settings",
              target_kind: "setting",
              changes: diff
            })

        updated
      end)
      |> case do
        {:ok, updated} ->
          settings_changed()
          {:ok, updated}

        error ->
          ImageFields.release(refs)
          error
      end
    end
  end

  defp audit_value(field, hash) when field in @image_keys and is_binary(hash),
    do: Base.encode16(hash, case: :lower)

  defp audit_value(_field, value), do: value

  @doc "Проверка имени и режима; общая для настройки и обновления."
  @spec check_settings(map()) :: {:ok, keyword()} | {:error, Error.t()}
  def check_settings(attrs) do
    Enum.reduce_while(attrs, {:ok, []}, fn
      {:name, nil}, acc ->
        {:cont, acc}

      {:name, name}, {:ok, changes} ->
        name = String.trim(name)

        if String.length(name) in 1..64,
          do: {:cont, {:ok, [name: name] ++ changes}},
          else:
            {:halt, {:error, Error.invalid("instance_name", "имя инстанса: от 1 до 64 символов")}}

      {:registration_mode, nil}, acc ->
        {:cont, acc}

      {:description, nil}, acc ->
        {:cont, acc}

      {:description, description}, {:ok, changes} ->
        description = String.trim(description)

        if String.length(description) <= 200,
          do: {:cont, {:ok, [description: description] ++ changes}},
          else:
            {:halt, {:error, Error.invalid("description", "описание инстанса — до 200 символов")}}

      {:max_saved_media, nil}, acc ->
        {:cont, acc}

      {:max_saved_media, count}, {:ok, changes} ->
        if count in 1..10_000,
          do: {:cont, {:ok, [max_saved_media: count] ++ changes}},
          else:
            {:halt,
             {:error,
              Error.invalid("max_saved_media", "число сохранённых медиа — от 1 до 10 000")}}

      {:max_bookmarks, nil}, acc ->
        {:cont, acc}

      {:max_bookmarks, count}, {:ok, changes} ->
        if count in 1..10_000,
          do: {:cont, {:ok, [max_bookmarks: count] ++ changes}},
          else:
            {:halt, {:error, Error.invalid("max_bookmarks", "число закладок — от 1 до 10 000")}}

      {:change_log_days, nil}, acc ->
        {:cont, acc}

      {:change_log_days, days}, {:ok, changes} ->
        if days in 1..365,
          do: {:cont, {:ok, [change_log_days: days] ++ changes}},
          else:
            {:halt, {:error, Error.invalid("change_log_days", "срок журнала: от 1 до 365 дней")}}

      {:allow_user_applications, value}, {:ok, changes} ->
        if is_boolean(value),
          do: {:cont, {:ok, [{:allow_user_applications, value} | changes]}},
          else:
            {:halt,
             {:error, Error.invalid("allow_user_applications", "Ожидается логическое значение")}}

      {:registration_mode, mode}, {:ok, changes} ->
        if mode in Settings.registration_modes(),
          do: {:cont, {:ok, [registration_mode: mode] ++ changes}},
          else: {:halt, {:error, Error.invalid("registration", "неизвестный режим регистрации")}}
    end)
  end

  @doc """
  Новое приглашение; код показывается один раз, в базе — только хеш. Создаёт администратор командой
  или в панели (`{:rpc | :panel, id}`), это и пишется в журнал.
  """
  @spec create_invite(Audit.actor(), non_neg_integer(), non_neg_integer()) ::
          {:ok, String.t(), Invite.t()}
  def create_invite({_source, created_by_id} = actor, expires_in_s, max_uses) do
    code = Secret.code()

    expires_at =
      if expires_in_s > 0, do: DateTime.add(DateTime.utc_now(), expires_in_s, :second)

    {:ok, invite} =
      Repo.transaction(fn ->
        invite =
          Repo.insert!(%Invite{
            id: Snowflake.next_id(),
            code_hash: Secret.code_hash(code),
            created_by_id: created_by_id,
            expires_at: expires_at,
            max_uses: max_uses
          })

        Audit.instance!(actor, %{
          kind: "instance.invite_create",
          target_kind: "instance_invite",
          target_id: invite.id,
          changes: %{"max_uses" => [nil, max_uses], "expires_in_s" => [nil, expires_in_s]}
        })

        invite
      end)

    {:ok, code, invite}
  end

  @typedoc "Приглашение для панели администратора: с создателем и состоянием."
  @type invite_view :: %{
          invite: Invite.t(),
          created_by: String.t() | nil,
          status: :active | :expired | :used_up | :revoked
        }

  @doc "Приглашения на инстанс для панели администратора (Р298): свежие первыми, с состоянием."
  @spec list_invites() :: [invite_view()]
  def list_invites do
    now = DateTime.utc_now()

    Repo.all(
      from i in Invite,
        left_join: u in Kitsulan.Identity.User,
        on: u.id == i.created_by_id,
        order_by: [desc: i.id],
        select: {i, u.username}
    )
    |> Enum.map(fn {invite, username} ->
      %{invite: invite, created_by: username, status: invite_status(invite, now)}
    end)
  end

  defp invite_status(invite, now) do
    cond do
      invite.revoked_at -> :revoked
      invite.expires_at && DateTime.compare(invite.expires_at, now) != :gt -> :expired
      invite.max_uses > 0 and invite.uses >= invite.max_uses -> :used_up
      true -> :active
    end
  end

  @doc "Отозвать приглашение (Р298): больше не тратится. Уже отозвано — успех."
  @spec revoke_invite(Audit.actor(), non_neg_integer()) :: :ok | {:error, Error.t()}
  def revoke_invite(actor, invite_id) do
    Repo.transaction(fn ->
      case Repo.one(from i in Invite, where: i.id == ^invite_id, lock: "FOR UPDATE") do
        nil ->
          Repo.rollback(Error.new(:not_found, "нет такого приглашения"))

        %Invite{revoked_at: nil} = invite ->
          invite |> Ecto.Changeset.change(revoked_at: DateTime.utc_now()) |> Repo.update!()

          Audit.instance!(actor, %{
            kind: "instance.invite_revoke",
            target_kind: "instance_invite",
            target_id: invite_id
          })

        _revoked ->
          :ok
      end
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  @doc """
  Шаг `:invite` для Ecto.Multi: тратит одно использование приглашения.
  Атомарно — предел использований не перешагнуть параллельными запросами.
  Инвайты гильдий (Р28) добавятся сюда же в Ш3.
  """
  @spec spend_invite_multi(Multi.t(), String.t()) :: Multi.t()
  def spend_invite_multi(multi, code) do
    Multi.run(multi, :invite, fn repo, _ ->
      now = DateTime.utc_now()

      query =
        from i in Invite,
          where:
            i.code_hash == ^Secret.code_hash(code) and is_nil(i.revoked_at) and
              (is_nil(i.expires_at) or i.expires_at > ^now) and
              (i.max_uses == 0 or i.uses < i.max_uses)

      case repo.update_all(query, inc: [uses: 1]) do
        {1, _} -> {:ok, :spent}
        {0, _} -> {:error, :invalid}
      end
    end)
  end
end
