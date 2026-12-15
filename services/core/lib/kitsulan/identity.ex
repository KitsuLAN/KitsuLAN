defmodule Kitsulan.Identity do
  @moduledoc """
  Личность и вход (docs/REWORK_PLAN.md § 3, контракт — identity.v1).

  Пользователь — Snowflake инстанса. Способы входа в Ш2 — пароль и коды
  восстановления; вход с другого устройства — `Kitsulan.Identity.Handoff`,
  passkey — в Ш5 (Р29). Устройство = сессия:
  клиент получает токен один раз, в базе только его SHA-256.

  О правилах инстанса (режим регистрации, приглашения) модуль не знает —
  их проверяет `Kitsulan.Registration`.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Kitsulan.{Account, Error, Files, Repo, Secret, Snowflake}

  alias Kitsulan.Identity.{
    Email,
    Attempts,
    Credential,
    Device,
    RecoveryCode,
    SecondFactor,
    User,
    Username
  }

  alias Kitsulan.Identity.LoginFactors
  @recovery_code_count 10
  # identity.v1.UserFlag: бит N — значение N перечисления.
  @admin_flag Bitwise.bsl(1, 2)
  @last_seen_step_s 60
  # Сессия в кеше (Р311): дольше — только если сброс где-то забыт.
  @session_cache_ms :timer.minutes(5)

  @typedoc """
  Устройство, которое входит: имя и клиент — с его слов, `remote_ip` — каким его видит ядро. Адрес в
  базе не хранится: он только для события «Новый вход» (`announce_login/3`).
  """
  @type device_attrs :: %{
          required(:name) => String.t(),
          required(:client_kind) => atom(),
          required(:client_version) => String.t(),
          optional(:remote_ip) => String.t()
        }
  @type session :: %{device: Device.t(), token: String.t()}

  # --- Учётная запись ---

  @doc """
  Добавляет в `multi` создание учётной записи: пользователь, пароль, коды
  восстановления, первое устройство. Поля проверяются до транзакции, пароль
  хешируется тоже до неё — Argon2 не держит транзакцию открытой.

  Шаги результата: `:user`, `:password`, `:recovery_codes` (коды открытым
  текстом — показать один раз), `:session`.
  """
  @spec account_multi(Multi.t(), map(), keyword()) :: {:ok, Multi.t()} | {:error, Error.t()}
  def account_multi(multi, attrs, opts \\ []) do
    with {:ok, username} <- check_username(attrs.username),
         :ok <- check_password(attrs.password),
         {:ok, display_name} <- check_display_name(attrs.display_name) do
      flags = if Keyword.get(opts, :admin, false), do: @admin_flag, else: 0
      password_hash = Argon2.hash_pwd_salt(attrs.password)

      user =
        %User{
          id: Snowflake.next_id(),
          username: username,
          display_name: display_name,
          flags: flags
        }
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.unique_constraint(:username)

      multi =
        multi
        |> Multi.insert(:user, user)
        |> Multi.insert(:password, fn %{user: user} ->
          %Credential{
            id: Snowflake.next_id(),
            user_id: user.id,
            kind: :password,
            secret: password_hash,
            secret_changed_at: DateTime.utc_now()
          }
        end)
        |> Multi.run(:recovery_codes, fn repo, %{user: user} ->
          {:ok, insert_recovery_codes(repo, user.id)}
        end)
        |> Multi.run(:session, fn repo, %{user: user} ->
          {:ok, create_session(repo, user.id, attrs.device)}
        end)

      {:ok, multi}
    end
  end

  @doc "Ошибка транзакции `account_multi/3` → ошибка домена."
  @spec account_error(atom(), term()) :: Error.t()
  def account_error(:user, %Ecto.Changeset{errors: [{:username, _} | _]}) do
    Error.new(:already_exists, "Имя пользователя занято",
      reason: :username_taken,
      field_violations: [Error.violation("username", "Имя пользователя занято", reason: :taken)]
    )
  end

  def account_error(step, reason) do
    Error.new(:internal, "не удалось создать учётную запись: #{step} #{inspect(reason)}")
  end

  @spec admin?(User.t()) :: boolean()
  def admin?(%User{flags: flags}), do: Bitwise.band(flags, @admin_flag) != 0

  # --- Вход ---

  @doc """
  Вход по имени пользователя и паролю. Для несуществующего имени — пустая
  проверка Argon2 той же стоимости: по времени ответа не узнать, есть ли
  такой пользователь. Пока идёт пауза после неудач подряд (Р151), пароль не
  проверяется — `RATE_LIMITED` с временем до её конца. Включён вход с кодом
  из приложения (Ш5.5а) — вместо сессии билет второго шага
  (`login_second_factor/2`).
  """
  @spec login(String.t(), String.t(), device_attrs()) ::
          {:ok, %{user: User.t(), session: session()}}
          | {:ok, %{email_code_required: true}}
          | {:ok, %{second_factor: SecondFactor.challenge()}}
          | {:error, Error.t()}
  def login(username, password, device), do: login(username, password, device, "")

  def login(username, password, device, email_code) do
    user = Email.user(username)
    credential = user && Repo.get_by(Credential, user_id: user.id, kind: :password)

    cond do
      credential && Attempts.paused_ms(credential) > 0 && String.contains?(username, "@") ->
        Argon2.no_user_verify()

        {:error,
         Error.new(:unauthenticated, "Неверное имя пользователя или пароль",
           reason: :wrong_credentials
         )}

      credential && Attempts.paused_ms(credential) > 0 ->
        {:error, Attempts.paused_error(credential)}

      credential && credential.can_login && Argon2.verify_pass(password, credential.secret) ->
        with nil <- user.deactivated_at,
             :ok <- Email.check_ip(user.id, Map.get(device, :remote_ip), email_code) do
          touch_credential(credential)

          totp = SecondFactor.enabled?(user.id)

          if totp or user.passkey_mfa do
            challenge = SecondFactor.challenge(credential, device)

            {:ok,
             %{second_factor: Map.merge(challenge, %{totp: totp, passkey: user.passkey_mfa})}}
          else
            session = create_session(Repo, user.id, device)
            announce_login(session, device)
            {:ok, %{user: user, session: session}}
          end
        else
          :required -> {:ok, %{email_code_required: true}}
          {:error, _} = error -> error
          _ -> {:error, deactivated()}
        end

      true ->
        if credential, do: Attempts.count_failure(credential), else: Argon2.no_user_verify()

        {:error,
         Error.new(:unauthenticated, "Неверное имя пользователя или пароль",
           reason: :wrong_credentials
         )}
    end
  end

  @doc """
  Второй шаг входа (Р407): билет из `login/3` и код из приложения, ключ
  или резервный код. Билет гаснет сам через 5 минут и сразу — если
  с тех пор сменили пароль; отключённого (Р125) не пускает и здесь.
  """
  @spec login_second_factor(String.t(), String.t(), String.t()) ::
          {:ok, %{user: User.t(), session: session()}} | {:error, Error.t()}
  def login_second_factor(ticket, code, remote_ip),
    do: login_second_factor(ticket, code, remote_ip, nil)

  def factor_options(ticket) do
    with {:ok, opened} <- SecondFactor.open_ticket(ticket),
         %User{deactivated_at: nil} <- Repo.get(User, opened.user_id),
         %Credential{} = password <-
           Repo.get_by(Credential, user_id: opened.user_id, kind: :password),
         true <- SecondFactor.same_password?(opened, password) do
      Kitsulan.Identity.Passkeys.factor_options(opened.user_id, Secret.hash(ticket))
    else
      _ -> {:error, SecondFactor.stale_ticket()}
    end
  end

  def login_second_factor(ticket, code, remote_ip, assertion) do
    with {:ok, opened} <- SecondFactor.open_ticket(ticket),
         %User{deactivated_at: nil} = user <- Repo.get(User, opened.user_id),
         %Credential{} = password <- Repo.get_by(Credential, user_id: user.id, kind: :password),
         true <- SecondFactor.same_password?(opened, password),
         :ok <- Email.check_ip(user.id, remote_ip, nil),
         :ok <- LoginFactors.verify(user.id, code, assertion, Secret.hash(ticket)) do
      device = Map.put(opened.device, :remote_ip, remote_ip)
      session = create_session(Repo, user.id, device)
      announce_login(session, device)
      {:ok, %{user: user, session: session}}
    else
      %User{} ->
        {:error, deactivated()}

      {:error, :wrong_code} ->
        {:error, Error.new(:unauthenticated, "Неверный код", reason: :wrong_code)}

      {:error, %Error{}} = error ->
        error

      _ ->
        {:error, SecondFactor.stale_ticket()}
    end
  end

  @doc "Пауза перед следующей попыткой после `failures` неудач подряд, мс; 0 — без паузы."
  @spec pause_ms(non_neg_integer()) :: non_neg_integer()
  defdelegate pause_ms(failures), to: Attempts

  @doc """
  Вход по коду восстановления. Код гасится атомарно: два одновременных
  запроса с одним кодом не войдут оба. `new_password`, если задан, заменяет
  пароль и закрывает все остальные сессии пользователя: смена пароля через
  восстановление — повод считать, что доступ мог быть у кого-то ещё.
  Пароль проверяется до того, как код погаснет.
  """
  @spec recover_with_code(String.t(), String.t(), String.t() | nil, device_attrs()) ::
          {:ok, %{user: User.t(), session: session(), recovery_codes_left: non_neg_integer()}}
          | {:error, Error.t()}
  def recover_with_code(username, code, new_password, device) do
    with :ok <- if(new_password, do: check_password(new_password, "new_password"), else: :ok),
         %User{} = user <- Repo.get_by(User, username: Username.normalize(username)) do
      Multi.new()
      |> Multi.run(:code, fn repo, _ -> spend_recovery_code(repo, user.id, code, :any) end)
      # Отключённый (Р125) не восстанавливается; код остаётся непогашенным — откат.
      |> Multi.run(:active, fn _, _ ->
        if user.deactivated_at, do: {:error, :deactivated}, else: {:ok, true}
      end)
      # Код сброса от администратора (Р12) снимает и вход с кодом из приложения (П11): иначе
      # человек, потерявший и телефон, и коды, не войдёт. Свой код TOTP не снимает.
      |> Multi.run(:totp, fn repo, %{code: kind} ->
        {:ok, if(kind == :admin, do: SecondFactor.remove(repo, user.id, :admin_code), else: 0)}
      end)
      |> maybe_replace_password(user.id, new_password)
      |> Multi.run(:session, fn repo, _ -> {:ok, create_session(repo, user.id, device)} end)
      |> maybe_revoke_other_sessions(user.id, new_password)
      |> Repo.transaction()
      |> case do
        {:ok, %{session: session} = steps} ->
          reset_password_failures(user.id)
          if steps.totp > 0, do: SecondFactor.announce(user.id)
          steps |> Map.get(:revoked_others, []) |> Enum.each(&announce_revoked/1)
          announce_login(session, device)

          {:ok,
           %{user: user, session: session, recovery_codes_left: recovery_codes_left(user.id)}}

        {:error, :code, :invalid, _} ->
          {:error, wrong_code()}

        {:error, :active, :deactivated, _} ->
          {:error, deactivated()}

        {:error, step, reason, _} ->
          {:error, Error.new(:internal, "восстановление не удалось: #{step} #{inspect(reason)}")}
      end
    else
      nil -> {:error, wrong_code()}
      {:error, %Error{}} = error -> error
    end
  end

  # --- Сессии и устройства ---

  @doc """
  Сессия по токену: действующее устройство и его пользователь. Из кеша (Р311) на 5 минут; отзыв
  устройства (`announce_revoked/1`) и изменение пользователя (`user_changed/1`) сбрасывают её сразу.
  """
  @spec authenticate(String.t()) :: {:ok, %{user: User.t(), device: Device.t()}} | :error
  def authenticate(token) do
    hash = Secret.hash(token)

    case Kitsulan.Cache.fetch({:session, hash}, fn -> load_session(hash) end,
           ttl: @session_cache_ms,
           deps: fn {device, user} -> [{:device, device.id}, {:user, user.id}] end
         ) do
      {:ok, {device, user}} ->
        touch_device(device)
        {:ok, %{user: user, device: device}}

      :none ->
        :error
    end
  end

  defp load_session(hash) do
    query =
      from d in Device,
        join: u in User,
        on: u.id == d.user_id,
        where: d.token_hash == ^hash and is_nil(d.revoked_at) and is_nil(d.reactivation_until),
        # Отключённый (Р125): его устройства и так отозваны — здесь на случай гонки.
        where: is_nil(u.deactivated_at) and is_nil(u.self_disabled_at),
        where: fragment("(? & 2) = 0", u.flags),
        select: {d, u}

    case Repo.one(query) do
      {device, user} -> {:ok, {device, user}}
      nil -> :none
    end
  end

  @typedoc "Способы входа глазами своих сессий: включён ли код из приложения и ключи доступа."
  @type security :: %{passkey_mfa: boolean(), totp_enabled: boolean(), passkeys: [Credential.t()]}

  @doc "Способы входа человека для своих сессий (`Synced`, `AccountSecurityUpdated`)."
  @spec security(non_neg_integer()) :: security()
  def security(user_id) do
    %{
      totp_enabled: SecondFactor.enabled?(user_id),
      passkey_mfa: LoginFactors.passkey?(user_id),
      passkeys: Kitsulan.Identity.Passkeys.list(user_id)
    }
  end

  @doc """
  Способы входа изменились (код из приложения, ключи; Ш5.5а, Ш5.5) — своим сессиям
  `AccountSecurityUpdated` с ними целиком, сообществам человека — есть ли второй фактор (Р364:
  требование второго фактора от модераторов). Звать после фиксации записи.
  """
  @spec announce_security(non_neg_integer()) :: :ok
  def announce_security(user_id) do
    :ok =
      Phoenix.PubSub.broadcast(
        Kitsulan.PubSub,
        "user:#{user_id}",
        {:account_security_changed, security(user_id)}
      )

    Kitsulan.Guilds.second_factor_changed(user_id)
  end

  @doc """
  Строка пользователя изменилась (профиль, отключение, права, удаление) — сессии в кеше перечитают её.
  Звать после фиксации записи.
  """
  @spec user_changed(non_neg_integer()) :: :ok
  def user_changed(user_id), do: Kitsulan.Cache.invalidate_dep({:user, user_id})

  @doc """
  Закрыть все сессии человека (Ш9а): устройства отозваны, сокеты шлюза закрываются с кодом 4009.
  Сколько закрыто.
  """
  @spec close_sessions(non_neg_integer()) :: non_neg_integer()
  def close_sessions(user_id) do
    ids = revoke_sessions(user_id)
    notify_revoked(ids)
    length(ids)
  end

  def revoke_sessions(user_id) do
    {_count, ids} =
      Repo.update_all(
        from(d in Device, where: d.user_id == ^user_id and is_nil(d.revoked_at), select: d.id),
        set: [revoked_at: DateTime.utc_now()]
      )

    ids
  end

  def notify_revoked(ids), do: Enum.each(ids, &announce_revoked/1)

  @doc """
  Код сброса доступа от администратора (Р12, П2): одноразовый, действует сутки; человек вводит его в
  обычном «восстановлении по коду» и задаёт новый пароль. Сам код хранится хешем — показывается один
  раз.
  """
  @spec issue_admin_recovery_code(Ecto.Repo.t() | module(), non_neg_integer()) :: String.t()
  def issue_admin_recovery_code(repo, user_id) do
    code = Secret.code()
    now = DateTime.utc_now()

    repo.insert_all(RecoveryCode, [
      %{
        user_id: user_id,
        code_hash: Secret.code_hash(code),
        inserted_at: now,
        expires_at: DateTime.add(now, 86_400, :second)
      }
    ])

    code
  end

  @doc """
  Забыть устройства (Р152): без входа дольше `ttl_days` (0 — никогда) и сверх `max_per_user` у
  человека — самые давние. Сокеты отозванных закрываются. Сколько отозвано.
  """
  @spec expire_devices(non_neg_integer(), pos_integer()) :: non_neg_integer()
  def expire_devices(ttl_days, max_per_user) do
    now = DateTime.utc_now()

    Repo.update_all(
      from(d in Device, where: d.reactivation_until <= ^now and is_nil(d.revoked_at)),
      set: [revoked_at: now]
    )

    {_, stale} =
      if ttl_days > 0 do
        before = DateTime.add(now, -ttl_days * 86_400, :second)

        Repo.update_all(
          from(d in Device,
            where: is_nil(d.revoked_at) and d.last_seen_at < ^before,
            select: d.id
          ),
          set: [revoked_at: now]
        )
      else
        {0, []}
      end

    %{rows: rows} =
      Repo.query!(
        """
        UPDATE devices SET revoked_at = $1
        WHERE id IN (
          SELECT id FROM (
            SELECT id, row_number() OVER (PARTITION BY user_id ORDER BY last_seen_at DESC) AS n
            FROM devices WHERE revoked_at IS NULL
          ) ranked WHERE n > $2
        )
        RETURNING id
        """,
        [now, max_per_user]
      )

    ids = stale ++ Enum.map(rows, &hd/1)
    Enum.each(ids, &announce_revoked/1)
    length(ids)
  end

  @doc "Закрывает сессию устройства. Уже закрытая — тоже успех."
  @spec logout(Device.t()) :: :ok
  def logout(%Device{id: id}) do
    revoke_query(from(d in Device, where: d.id == ^id))
    announce_revoked(id)
    :ok
  end

  @doc "Отзывает своё устройство. Чужое или несуществующее — NOT_FOUND."
  @spec revoke_device(User.t(), non_neg_integer()) :: :ok | {:error, Error.t()}
  def revoke_device(%User{id: user_id}, device_id) do
    query = from d in Device, where: d.id == ^device_id and d.user_id == ^user_id

    if Repo.exists?(query) do
      revoke_query(query)
      announce_revoked(device_id)
      :ok
    else
      {:error, Error.new(:not_found, "устройство не найдено")}
    end
  end

  @spec list_devices(User.t()) :: [Device.t()]
  def list_devices(%User{id: user_id}) do
    Repo.all(
      from d in Device,
        where: d.user_id == ^user_id and is_nil(d.revoked_at),
        order_by: [desc: d.last_seen_at]
    )
  end

  @doc """
  Учётная запись глазами владельца; `password_changed_at` — когда пароль
  задан или сменён последний раз, nil — пароля нет.
  """
  @spec account(User.t()) :: %{
          user: User.t(),
          credentials: [Credential.t()],
          recovery_codes_left: non_neg_integer(),
          password_changed_at: DateTime.t() | nil
        }
  def account(%User{id: user_id} = user) do
    credentials = Repo.all(from c in Credential, where: c.user_id == ^user_id, order_by: c.id)
    password = Enum.find(credentials, &(&1.kind == :password))

    %{
      user: user,
      credentials: credentials,
      recovery_codes_left: recovery_codes_left(user_id),
      password_changed_at: password && password.secret_changed_at
    }
  end

  @doc "Новый набор кодов восстановления после подтверждения паролем или ключом; старые гаснут."
  @spec regenerate_recovery_codes(User.t(), proof()) :: {:ok, [String.t()]} | {:error, Error.t()}
  def regenerate_recovery_codes(%User{id: user_id}, proof) do
    with :ok <- confirm(user_id, proof),
         do: Repo.transaction(fn repo -> replace_recovery_codes(repo, user_id) end)
  end

  # --- Профиль и пароль ---

  @doc """
  Изменить профиль: `attrs` — `%{username: строка | nil, display_name: строка | nil}` и, по желанию,
  `avatar_blake3` и `banner_blake3` (32 байта BLAKE3; пусто — убрать; нет или nil — не менять). Правила
  имён — как при регистрации; занятое имя — ALREADY_EXISTS. Ошибки — у полей запроса `UpdateProfile`.
  Ссылку в Kitsunebi на новую картинку ставит вызывающий (`Kitsulan.Profiles`), ссылка на заменённую
  снимается здесь — в той же транзакции. Кому показать новое — решает вызывающий.
  """
  @spec update_profile(User.t(), map()) :: {:ok, User.t()} | {:error, Error.t()}
  def update_profile(%User{} = user, attrs) do
    # Поле с тем же значением — не изменение: ни записи, ни версии, ни события.
    case with(
           {:ok, changes} <- profile_changes(attrs),
           changes = Kitsulan.InstanceBadges.filter_hidden(user, changes),
           do: {:ok, Map.reject(changes, fn {key, value} -> Map.get(user, key) == value end)}
         ) do
      {:ok, changes} when map_size(changes) == 0 ->
        {:ok, user}

      {:ok, changes} ->
        # Свой профиль — строка потока аккаунта (Р87).
        Account.change(user.id, fn version ->
          user
          |> Ecto.Changeset.change(Map.put(changes, :version, version))
          |> Ecto.Changeset.unique_constraint(:username)
          |> Repo.update()
          |> tap(fn
            # Заменённые и убранные картинки — в очередь снятия ссылок (30.11).
            {:ok, _updated} -> Files.release_profile_images!(replaced_images(user, changes))
            _error -> :ok
          end)
        end)
        |> case do
          {:ok, user, _version} ->
            user_changed(user.id)
            {:ok, user}

          {:error, changeset} ->
            {:error, account_error(:user, changeset)}
        end

      error ->
        error
    end
  end

  defp profile_changes(attrs) do
    with {:ok, username} <- maybe(attrs.username, &check_username/1),
         {:ok, name} <- maybe(attrs.display_name, &check_display_name/1),
         {:ok, about} <- about_changes(attrs),
         {:ok, details} <- Kitsulan.Identity.ProfileDetails.changes(attrs),
         {:ok, images} <- image_changes(attrs) do
      names =
        Map.reject(
          %{username: username, display_name: name},
          fn {_k, v} -> is_nil(v) end
        )

      {:ok, names |> Map.merge(about) |> Map.merge(images) |> Map.merge(details)}
    end
  end

  @doc "Проверка полей основного профиля и профиля участника."
  def about_changes(attrs) do
    with {:ok, bio} <- maybe(attrs[:bio], &check_about(&1, "bio", 320, "«о себе»")),
         {:ok, pronouns} <-
           maybe(attrs[:pronouns], &check_about(&1, "pronouns", 40, "местоимения")) do
      {:ok, Map.reject(%{bio: bio, pronouns: pronouns}, fn {_, value} -> is_nil(value) end)}
    end
  end

  # «О себе» и местоимения (Р293): обрезаются по краям, пусто — убрать.
  defp check_about(value, field, max, what) do
    value = String.trim(value)

    if String.length(value) <= max,
      do: {:ok, value},
      else:
        {:error,
         Error.invalid(field, "#{what}: не длиннее #{max} символов",
           reason: :too_long,
           params: %{max: max, unit: :chars}
         )}
  end

  # Картинки профиля: нет ключа или nil — не менять, пусто — убрать (nil в базе), 32 байта — новая.
  defp image_changes(attrs) do
    Enum.reduce_while([:avatar_blake3, :banner_blake3], {:ok, %{}}, fn field, {:ok, acc} ->
      case Map.get(attrs, field) do
        nil ->
          {:cont, {:ok, acc}}

        "" ->
          {:cont, {:ok, Map.put(acc, field, nil)}}

        <<_::binary-size(32)>> = hash ->
          {:cont, {:ok, Map.put(acc, field, hash)}}

        _other ->
          {:halt,
           {:error, Error.invalid(Atom.to_string(field), "32 байта BLAKE3", reason: :bad_format)}}
      end
    end)
  end

  defp replaced_images(user, changes) do
    for field <- [:avatar_blake3, :banner_blake3],
        Map.has_key?(changes, field),
        old = Map.get(user, field),
        old != nil,
        do: old
  end

  defp maybe(nil, _check), do: {:ok, nil}
  defp maybe(value, check), do: check.(value)

  @doc """
  Сменить пароль, подтвердив текущим — или ключом, которым можно восстанавливать доступ (Ш5.5):
  забывший пароль входит ключом и задаёт новый. Сессии остальных устройств гаснут, как при смене
  пароля через восстановление (Р31): кто-то мог знать старый. Сессия `current` остаётся — с этого
  устройства пароль и меняют.
  """
  @spec change_password(User.t(), Device.t(), proof(), String.t()) ::
          {:ok, %{revoked_devices: non_neg_integer()}} | {:error, Error.t()}
  def change_password(%User{id: user_id}, %Device{} = current, proof, new_password) do
    with :ok <- check_password(new_password, "new_password"),
         :ok <- confirm(user_id, proof, "current_password", recover: true) do
      hash = Argon2.hash_pwd_salt(new_password)

      {:ok, ids} =
        Repo.transaction(fn repo ->
          repo.update_all(
            from(c in Credential, where: c.user_id == ^user_id and c.kind == :password),
            set: [
              secret: hash,
              secret_changed_at: DateTime.utc_now(),
              updated_at: DateTime.utc_now()
            ]
          )

          {_count, ids} =
            repo.update_all(
              from(d in Device,
                where: d.user_id == ^user_id and d.id != ^current.id and is_nil(d.revoked_at),
                select: d.id
              ),
              set: [revoked_at: DateTime.utc_now()]
            )

          ids
        end)

      Enum.each(ids, &announce_revoked/1)
      {:ok, %{revoked_devices: length(ids)}}
    end
  end

  @typedoc "Подтверждение действия: пароль или ответ своего ключа (Ш5.5)."
  @type proof :: String.t() | {:passkey, Kitsulan.Identity.Passkeys.assertion()}

  @doc """
  Подтверждение действия паролем или ключом (Ш5.5): `:ok` или PERMISSION_DENIED у поля `field`
  запроса (у ключа — `passkey`). `recover: true` — только ключом, которым можно восстанавливать
  доступ: смена пароля без текущего.
  """
  @spec confirm(non_neg_integer(), proof(), String.t(), keyword()) :: :ok | {:error, Error.t()}
  def confirm(user_id, proof, field \\ "password", opts \\ [])

  def confirm(user_id, {:passkey, assertion}, _field, opts) do
    case Kitsulan.Identity.Passkeys.confirm(user_id, assertion, opts) do
      :ok ->
        :ok

      {:error, %Error{code: :failed_precondition}} = error ->
        error

      # Отказ ключа — не 401: клиент принял бы его за истёкшую сессию.
      {:error, %Error{message: message}} ->
        {:error,
         Error.new(:permission_denied, message,
           reason: :passkey_refused,
           field_violations: [Error.violation("passkey", message, reason: :wrong)]
         )}
    end
  end

  def confirm(user_id, password, field, _opts) when is_binary(password) do
    with {:ok, _credential} <- verify_password(user_id, password, field), do: :ok
  end

  @doc """
  Подтверждение паролем: `{:ok, способ_входа}` или PERMISSION_DENIED с
  нарушением у поля `field` запроса.
  """
  @spec verify_password(non_neg_integer(), String.t(), String.t()) ::
          {:ok, Credential.t()} | {:error, Error.t()}
  def verify_password(user_id, password, field \\ "current_password") do
    credential = Repo.get_by(Credential, user_id: user_id, kind: :password)

    if credential && Argon2.verify_pass(password, credential.secret) do
      {:ok, credential}
    else
      unless credential, do: Argon2.no_user_verify()

      {:error,
       Error.new(:permission_denied, "неверный пароль",
         reason: :wrong_password,
         field_violations: [Error.violation(field, "неверный пароль", reason: :wrong)]
       )}
    end
  end

  # --- Проверки полей ---

  defp check_username(username) do
    username = Username.normalize(username)

    case Username.validate(username) do
      :ok ->
        {:ok, username}

      {:error, text, reason, params} ->
        {:error, Error.invalid("username", text, reason: reason, params: params)}
    end
  end

  defp check_password(password, field \\ "password") do
    cond do
      String.length(password) < 8 ->
        {:error,
         Error.invalid(field, "пароль: не короче 8 символов",
           reason: :too_short,
           params: %{min: 8, unit: :chars}
         )}

      byte_size(password) > 1024 ->
        {:error,
         Error.invalid(field, "пароль: не длиннее 1024 байт",
           reason: :too_long,
           params: %{max: 1024, unit: :bytes}
         )}

      true ->
        :ok
    end
  end

  defp check_display_name(name) do
    name = String.trim(name)

    if String.length(name) <= 64,
      do: {:ok, name},
      else:
        {:error,
         Error.invalid("display_name", "имя: не длиннее 64 символов",
           reason: :too_long,
           params: %{max: 64, unit: :chars}
         )}
  end

  # --- Внутреннее ---

  @doc """
  Новая сессия — после проверки входа вызывающим (`Kitsulan.Identity.Handoff`). Любой вход — новая
  сессия; вход до срока отменяет удаление учётной записи (Р287). Об этом входе остальным сессиям
  сообщает вызывающий после своей транзакции — `announce_login/3`.
  """
  @spec create_session(Ecto.Repo.t() | module(), non_neg_integer(), device_attrs()) :: session()
  def create_session(repo, user_id, device) do
    {:ok, result} = repo.transaction(fn -> insert_session(repo, user_id, device) end)
    result
  end

  defp insert_session(repo, user_id, device) do
    disabled =
      repo.one!(
        from u in User,
          where: u.id == ^user_id,
          where: fragment("(? & 2) = 0", u.flags),
          select: not is_nil(u.self_disabled_at),
          lock: "FOR NO KEY UPDATE"
      )

    until_at = if disabled, do: DateTime.add(DateTime.utc_now(), 300, :second)
    token = Secret.token()
    Kitsulan.Identity.Deletion.cancel(repo, user_id)

    repo.update_all(from(u in User, where: u.id == ^user_id),
      set: [last_active_at: DateTime.utc_now()]
    )

    device =
      repo.insert!(%Device{
        id: Snowflake.next_id(),
        user_id: user_id,
        name: String.slice(device.name, 0, 64),
        client_kind: device.client_kind,
        client_version: String.slice(device.client_version, 0, 32),
        reactivation_until: until_at,
        token_hash: Secret.hash(token),
        last_seen_at: DateTime.utc_now()
      })

    if disabled,
      do: %{device: device, token: "", reactivation_ticket: token},
      else: %{device: device, token: token}
  end

  @doc """
  «Новый вход» (Р317): остальным сессиям человека — какое устройство вошло и откуда; любой вход, кроме
  создания учётной записи. Вызывается после транзакции входа. `approved_by` — устройство, которое
  подтвердило вход с другого устройства: ему событие не нужно.
  """
  @spec announce_login(session(), device_attrs(), non_neg_integer() | nil) :: :ok
  def announce_login(%{device: device}, attrs, approved_by \\ nil) do
    if is_nil(device.reactivation_until) do
      Phoenix.PubSub.broadcast(
        Kitsulan.PubSub,
        "user:#{device.user_id}",
        {:new_login,
         %{device: device, remote_ip: Map.get(attrs, :remote_ip, ""), approved_by: approved_by}}
      )
    end

    :ok
  end

  @doc """
  Новый набор кодов восстановления вместо старых — в транзакции вызывающего.
  Коды показываются один раз; в базе — хеши.
  """
  @spec replace_recovery_codes(Ecto.Repo.t() | module(), non_neg_integer()) :: [String.t()]
  def replace_recovery_codes(repo, user_id) do
    repo.delete_all(from r in RecoveryCode, where: r.user_id == ^user_id)
    insert_recovery_codes(repo, user_id)
  end

  @doc """
  Погасить код восстановления атомарно. `:own` — только свои коды, `:any` — и код сброса от администратора до его срока (П2). `{:ok, :own | :admin}` —
  какой код погашен.
  """
  @spec spend_recovery_code(Ecto.Repo.t() | module(), non_neg_integer(), String.t(), :own | :any) ::
          {:ok, :own | :admin} | {:error, :invalid}
  def spend_recovery_code(repo, user_id, code, which) do
    now = DateTime.utc_now()

    query =
      from r in RecoveryCode,
        where:
          r.user_id == ^user_id and r.code_hash == ^Secret.code_hash(code) and is_nil(r.used_at),
        # Код сброса от администратора — до срока (П2).
        where: is_nil(r.expires_at) or r.expires_at > ^now,
        select: r.expires_at

    query = if which == :own, do: where(query, [r], is_nil(r.expires_at)), else: query

    case repo.update_all(query, set: [used_at: now]) do
      {1, [nil]} -> {:ok, :own}
      {1, [_expires_at]} -> {:ok, :admin}
      {0, _} -> {:error, :invalid}
    end
  end

  defp insert_recovery_codes(repo, user_id) do
    codes = for _ <- 1..@recovery_code_count, do: Secret.code()
    now = DateTime.utc_now()

    repo.insert_all(
      RecoveryCode,
      Enum.map(codes, &%{user_id: user_id, code_hash: Secret.code_hash(&1), inserted_at: now})
    )

    codes
  end

  defp maybe_revoke_other_sessions(multi, _user_id, nil), do: multi

  defp maybe_revoke_other_sessions(multi, user_id, _new_password) do
    Multi.run(multi, :revoked_others, fn repo, %{session: %{device: current}} ->
      {_count, ids} =
        repo.update_all(
          from(d in Device,
            where: d.user_id == ^user_id and d.id != ^current.id and is_nil(d.revoked_at),
            select: d.id
          ),
          set: [revoked_at: DateTime.utc_now()]
        )

      {:ok, ids}
    end)
  end

  # Письмо позволяет только сменить пароль. Новый вход проходит все проверки.
  def reset_email_password(uid, new_password, authorize) do
    with :ok <- check_password(new_password, "new_password") do
      hash = Argon2.hash_pwd_salt(new_password)

      result =
        Repo.transaction(fn ->
          authorize.()
          now = DateTime.utc_now()

          {1, _} =
            Repo.update_all(
              from(c in Credential, where: c.user_id == ^uid and c.kind == :password),
              set: [
                secret: hash,
                secret_changed_at: now,
                updated_at: now,
                failed_attempts: 0,
                locked_until: nil
              ]
            )

          {_, ids} =
            Repo.update_all(
              from(d in Device, where: d.user_id == ^uid and is_nil(d.revoked_at), select: d.id),
              set: [revoked_at: now]
            )

          ids
        end)

      with {:ok, ids} <- result do
        Enum.each(ids, &announce_revoked/1)
      end
    end
  end

  defp maybe_replace_password(multi, _user_id, nil), do: multi

  defp maybe_replace_password(multi, user_id, password) do
    hash = Argon2.hash_pwd_salt(password)
    now = DateTime.utc_now()

    Multi.run(multi, :password, fn repo, _ ->
      repo.insert(
        %Credential{
          id: Snowflake.next_id(),
          user_id: user_id,
          kind: :password,
          secret: hash,
          secret_changed_at: now
        },
        on_conflict: [set: [secret: hash, secret_changed_at: now, updated_at: now]],
        conflict_target: {:unsafe_fragment, "(user_id) WHERE kind = 1"}
      )
    end)
  end

  defp recovery_codes_left(user_id) do
    Repo.aggregate(
      # Свои коды; код сброса от администратора (П2) — не из набора.
      from(r in RecoveryCode,
        where: r.user_id == ^user_id and is_nil(r.used_at) and is_nil(r.expires_at)
      ),
      :count
    )
  end

  defp revoke_query(query) do
    Repo.update_all(from(d in query, where: is_nil(d.revoked_at)),
      set: [revoked_at: DateTime.utc_now()]
    )
  end

  # Удачный вход: отметка и сброс неудач подряд (Р151).
  defp touch_credential(credential) do
    Repo.update_all(from(c in Credential, where: c.id == ^credential.id),
      set: [last_used_at: DateTime.utc_now(), failed_attempts: 0, locked_until: nil]
    )
  end

  # Восстановление по коду — тоже сброс паузы пароля (Р151).
  defp reset_password_failures(user_id) do
    Repo.update_all(from(c in Credential, where: c.user_id == ^user_id and c.kind == :password),
      set: [failed_attempts: 0, locked_until: nil]
    )
  end

  # Отметку «последний раз видели» пишем не чаще раза в минуту. Устройство из кеша сессий — со старой
  # отметкой, поэтому раз в минуту считает `RateLimit`, а не строка.
  defp touch_device(%Device{id: id, user_id: user_id, last_seen_at: last_seen_at}) do
    now = DateTime.utc_now()

    if DateTime.diff(now, last_seen_at) >= @last_seen_step_s and
         Kitsulan.RateLimit.hit({:device_seen, id}, 1, @last_seen_step_s * 1000) == :ok do
      Repo.update_all(from(d in Device, where: d.id == ^id), set: [last_seen_at: now])
      Repo.update_all(from(u in User, where: u.id == ^user_id), set: [last_active_at: now])
    end
  end

  # Сессия шлюза отозванного устройства закрывается с кодом 4009; сессия в кеше (Р311) — сбрасывается.
  # Зовут после записи отзыва.
  defp announce_revoked(device_id) do
    Kitsulan.Cache.invalidate_dep({:device, device_id})
    Phoenix.PubSub.broadcast(Kitsulan.PubSub, "device:#{device_id}", :device_revoked)
  end

  defp wrong_code,
    do:
      Error.new(:unauthenticated, "Неверное имя пользователя или код восстановления",
        reason: :wrong_recovery_code
      )

  defp deactivated,
    do:
      Error.new(:permission_denied, "Учётная запись отключена администратором сервера",
        reason: :account_deactivated
      )
end
