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
  alias Kitsulan.{Audit, Error, Repo, Secret, Snowflake}
  alias Kitsulan.Instance.{Invite, Key, Settings}

  @default_name "KitsuLAN"
  # Р28: по умолчанию — по приглашению.
  @default_registration :invite_only

  @protocol_versions {1, 1}

  # Пределы инстанса, которые клиент проверяет до отправки
  # (instance.v1.InstanceLimits). Размеры вложений задаёт администратор
  # (`KITSULAN_MAX_ATTACHMENT_BYTES`, `KITSULAN_LARGE_ATTACHMENT_BYTES`).
  @limits %{
    max_message_length: 4_000,
    # Р219: вложение — до 4 ГиБ; больше 50 МиБ — большое: по частям и с торрентом (Р202).
    max_attachment_bytes: 4 * 1024 * 1024 * 1024,
    large_attachment_bytes: 50 * 1024 * 1024,
    max_attachments_per_message: 10,
    max_guilds_per_user: 100,
    presence_full_guild_limit: 250,
    # Аватар или баннер профиля (30.11): анимированный GIF бывает тяжёлым.
    max_profile_image_bytes: 10 * 1024 * 1024
  }

  @doc "Пределы инстанса (`InstanceLimits`)."
  @spec limits() :: map()
  def limits do
    %{
      @limits
      | presence_full_guild_limit: presence_full_guild_limit(),
        max_attachment_bytes:
          Application.get_env(:kitsulan, :max_attachment_bytes, @limits.max_attachment_bytes),
        large_attachment_bytes:
          Application.get_env(:kitsulan, :large_attachment_bytes, @limits.large_attachment_bytes)
    }
    |> Map.put(:max_voice_bitrate, Kitsulan.Voice.max_bitrate())
  end

  @doc """
  До скольких участников присутствие гильдии рассылается всем её сессиям;
  больше — только наблюдающим (`WatchPresence`).
  """
  @spec presence_full_guild_limit() :: pos_integer()
  def presence_full_guild_limit do
    Application.get_env(:kitsulan, :presence_full_guild_limit, @limits.presence_full_guild_limit)
  end

  @doc "Настройки; строка создаётся при первом обращении."
  @spec settings() :: Settings.t()
  def settings do
    Repo.get(Settings, 1) ||
      (
        Repo.insert!(
          %Settings{id: 1, name: @default_name, registration_mode: @default_registration},
          on_conflict: :nothing
        )

        Repo.get!(Settings, 1)
      )
  end

  @spec setup_required?(Settings.t()) :: boolean()
  def setup_required?(%Settings{setup_completed_at: at} \\ settings()), do: is_nil(at)

  @doc "Сведения для `GetInstanceInfo` и `Hello`."
  @spec info() :: map()
  def info do
    settings = settings()
    {min_version, max_version} = @protocol_versions

    %{
      public_key: Key.public_key(),
      name: settings.name,
      description: settings.description,
      registration: settings.registration_mode,
      limits: limits(),
      min_protocol_version: min_version,
      max_protocol_version: max_version,
      server_time_ms: System.os_time(:millisecond),
      setup_required: setup_required?(settings),
      static_url: Application.get_env(:kitsulan, :static_url, ""),
      files_url: Kitsulan.Files.url() || "",
      voice: Kitsulan.Voice.enabled?()
    }
  end

  @doc """
  Имя, описание, режим регистрации и срок журнала; незаданное не меняется. Изменённое — в журнал
  инстанса (Р149, П6) «было → стало».
  """
  @spec update_settings(Audit.actor(), map()) :: {:ok, Settings.t()} | {:error, Error.t()}
  def update_settings(actor, attrs) do
    with {:ok, changes} <- check_settings(attrs) do
      current = settings()

      diff =
        for {field, value} <- changes, Map.fetch!(current, field) != value, into: %{} do
          {Atom.to_string(field), [Map.fetch!(current, field), value]}
        end

      Repo.transaction(fn ->
        updated = current |> Ecto.Changeset.change(changes) |> Repo.update!()

        if diff != %{},
          do:
            Audit.instance!(actor, %{
              kind: "instance.settings",
              target_kind: "setting",
              changes: diff
            })

        updated
      end)
    end
  end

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

      {:change_log_days, nil}, acc ->
        {:cont, acc}

      {:change_log_days, days}, {:ok, changes} ->
        if days in 1..365,
          do: {:cont, {:ok, [change_log_days: days] ++ changes}},
          else:
            {:halt, {:error, Error.invalid("change_log_days", "срок журнала: от 1 до 365 дней")}}

      {:registration_mode, mode}, {:ok, changes} ->
        if mode in Settings.registration_modes(),
          do: {:cont, {:ok, [registration_mode: mode] ++ changes}},
          else: {:halt, {:error, Error.invalid("registration", "неизвестный режим регистрации")}}
    end)
  end

  @doc "Новое приглашение; код показывается один раз, в базе — только хеш."
  @spec create_invite(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, String.t(), Invite.t()}
  def create_invite(created_by_id, expires_in_s, max_uses) do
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

        Audit.instance!({:rpc, created_by_id}, %{
          kind: "instance.invite_create",
          target_kind: "instance_invite",
          target_id: invite.id,
          changes: %{"max_uses" => [nil, max_uses], "expires_in_s" => [nil, expires_in_s]}
        })

        invite
      end)

    {:ok, code, invite}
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
            i.code_hash == ^Secret.code_hash(code) and
              (is_nil(i.expires_at) or i.expires_at > ^now) and
              (i.max_uses == 0 or i.uses < i.max_uses)

      case repo.update_all(query, inc: [uses: 1]) do
        {1, _} -> {:ok, :spent}
        {0, _} -> {:error, :invalid}
      end
    end)
  end
end
