defmodule Kitsulan.Identity.Passkeys do
  @moduledoc """
  Passkey (WebAuthn, Ш5.5, Р29): регистрация, вход без имени пользователя и подтверждение действий
  ключом. Подпись проверяет `wax_`. Аттестацию не спрашиваем: ключ — способ входа, а не
  сертифицированное устройство. Проверку человека (PIN, палец) требуем: ключ заменяет и пароль, и код
  из приложения.

  - Ключ привязан к имени инстанса (RP ID — `KITSULAN_HOST`, `config :kitsulan, :passkeys`); по
    голому IP ключей нет (`available?/0`), команды — FAILED_PRECONDITION.
  - Вызов — 32 случайных байта от ядра; в базе — его хеш, назначение и человек; годится один раз и
    5 минут.
  - Счётчик подписей растёт; ключ, приславший не больший (кроме ключей, что всегда шлют 0), —
    копия: отказ.
  - Подтверждение ключом заменяет пароль в командах, которые его просят (`Kitsulan.Identity.confirm/4`);
    смена пароля ключом — только ключом, которым можно восстанавливать доступ (`can_recover`).
  """

  import Ecto.Query

  require Logger

  alias Kitsulan.{Error, Identity, Instance, Repo, Secret, Snowflake}
  alias Kitsulan.Identity.{Credential, LoginFactors, User}

  @ttl_s 300
  @purposes %{registration: 1, login: 2, confirm: 3}
  @max_label 64

  @typedoc "Ответ ключа на вызов (`PasskeyAssertion`)."
  @type assertion :: %{
          challenge: binary(),
          credential_id: binary(),
          client_data_json: binary(),
          authenticator_data: binary(),
          signature: binary(),
          user_handle: binary()
        }

  @typedoc "Варианты для `navigator.credentials.get`."
  @type request_options :: %{
          challenge: binary(),
          rp_id: String.t(),
          timeout_ms: pos_integer(),
          allow: [binary()]
        }

  @doc "Есть ли у инстанса ключи: имя в DNS или localhost, не голый IP."
  @spec available?() :: boolean()
  def available?, do: config() != nil

  # --- Регистрация ---

  @doc "Варианты для `navigator.credentials.create`: вызов, инстанс, человек, его ключи."
  @spec registration_options(User.t()) :: {:ok, map()} | {:error, Error.t()}
  def registration_options(%User{} = user) do
    with {:ok, config} <- enabled() do
      {:ok,
       %{
         challenge: issue(:registration, user.id),
         rp_id: config.rp_id,
         rp_name: Instance.settings().name,
         user_handle: <<user.id::64>>,
         user_name: user.username,
         user_display_name:
           if(user.display_name in [nil, ""], do: user.username, else: user.display_name),
         timeout_ms: @ttl_s * 1000,
         exclude: passkey_ids(user.id)
       }}
    end
  end

  @doc """
  Сохранить ключ после ответа браузера. Подтверждение (пароль или другой ключ) проверяет вызывающий
  — до этой функции. `attrs`: `challenge`, `client_data_json`, `attestation_object`, `label`.
  """
  @spec register(User.t(), map()) :: {:ok, Credential.t()} | {:error, Error.t()}
  def register(%User{id: user_id}, attrs) do
    with {:ok, config} <- enabled(),
         {:ok, label} <- check_label(attrs.label),
         :ok <- redeem(attrs.challenge, :registration, user_id),
         {:ok, {auth_data, _attestation}} <-
           Wax.register(
             attrs.attestation_object,
             attrs.client_data_json,
             wax_challenge(:registration, config, attrs.challenge)
           )
           |> refused("Браузер прислал ключ, который не проходит проверку — попробуйте ещё раз") do
      credential = auth_data.attested_credential_data

      %Credential{
        id: Snowflake.next_id(),
        user_id: user_id,
        kind: :passkey,
        label: label,
        can_login: true,
        can_recover: true,
        passkey_id: credential.credential_id,
        public_key: raw_cose_key(attrs.attestation_object),
        sign_count: auth_data.sign_count,
        secret_changed_at: DateTime.utc_now()
      }
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.unique_constraint(:passkey_id, name: :credentials_passkey_id_index)
      |> Repo.insert()
      |> case do
        {:ok, credential} ->
          {:ok, credential}

        {:error, _changeset} ->
          {:error, Error.new(:already_exists, "Этот ключ уже добавлен", reason: :passkey_exists)}
      end
    end
  end

  @doc "Ключи человека — по порядку добавления."
  @spec list(non_neg_integer()) :: [Credential.t()]
  def list(user_id) do
    Repo.all(
      from c in Credential, where: c.user_id == ^user_id and c.kind == :passkey, order_by: c.id
    )
  end

  @doc "Переименовать свой ключ. Чужой или нет — NOT_FOUND."
  @spec rename(User.t(), non_neg_integer(), String.t()) ::
          {:ok, Credential.t()} | {:error, Error.t()}
  def rename(%User{id: user_id}, credential_id, label) do
    with {:ok, label} <- check_label(label),
         {1, [credential]} <-
           Repo.update_all(
             from(c in Credential,
               where: c.id == ^credential_id and c.user_id == ^user_id and c.kind == :passkey,
               select: c
             ),
             set: [label: label, updated_at: DateTime.utc_now()]
           ) do
      {:ok, credential}
    else
      {0, _} -> {:error, not_found()}
      {:error, %Error{}} = error -> error
    end
  end

  @doc "Удалить свой ключ; подтверждение проверяет вызывающий. Чужой или нет — NOT_FOUND."
  @spec delete(User.t(), non_neg_integer()) :: :ok | {:error, Error.t()}
  def delete(%User{id: user_id}, credential_id) do
    case Repo.transaction(fn ->
           required = LoginFactors.lock(user_id)

           {count, _} =
             Repo.delete_all(
               from c in Credential,
                 where: c.id == ^credential_id and c.user_id == ^user_id and c.kind == :passkey
             )

           if count == 0, do: Repo.rollback(not_found())
           if required and passkey_ids(user_id) == [], do: LoginFactors.remove_passkey(user_id)
           :ok
         end) do
      {:ok, :ok} -> :ok
      error -> error
    end
  end

  # В отличие от самостоятельного входа вызов привязан к пользователю и первому шагу.
  def factor_options(uid, binding) do
    with {:ok, cfg} <- enabled(),
         true <- LoginFactors.passkey?(uid),
         [_ | _] = ids <- passkey_ids(uid) do
      {:ok, request_options(cfg, issue(:login, uid, binding), ids)}
    else
      _ -> {:error, refused()}
    end
  end

  def verify_factor(uid, assertion, binding) do
    with {:ok, cfg} <- enabled(),
         :ok <- redeem(assertion.challenge, :login, uid, binding),
         %Credential{user_id: ^uid, can_login: true} = key <-
           by_passkey_id(assertion.credential_id),
         :ok <- same_user_handle(key, assertion.user_handle),
         :ok <- verify(cfg, :login, assertion, key) do
      :ok
    else
      _ -> {:error, refused()}
    end
  end

  # --- Вход ---

  @doc "Варианты входа без имени пользователя: браузер предложит любой ключ инстанса."
  @spec login_options() :: {:ok, request_options()} | {:error, Error.t()}
  def login_options do
    with {:ok, config} <- enabled(),
         do: {:ok, request_options(config, issue(:login, nil), [])}
  end

  @doc """
  Вход ключом: сессия, как после пароля, но без кода из приложения — ключ уже проверил человека.
  Отключённого (Р125) не пускает.
  """
  @spec login(assertion(), Identity.device_attrs()) ::
          {:ok, %{user: User.t(), session: Identity.session()}} | {:error, Error.t()}
  def login(assertion, device) do
    with {:ok, config} <- enabled(),
         :ok <- redeem(assertion.challenge, :login, nil),
         %Credential{can_login: true} = credential <- by_passkey_id(assertion.credential_id),
         :ok <- same_user_handle(credential, assertion.user_handle),
         :ok <- verify(config, :login, assertion, credential),
         %User{} = user <- Repo.get(User, credential.user_id) do
      if user.deactivated_at,
        do:
          {:error,
           Error.new(:permission_denied, "Учётная запись отключена администратором сервера",
             reason: :account_deactivated
           )},
        else: {:ok, %{user: user, session: login_session(user, device)}}
    else
      {:error, %Error{}} = error -> error
      _ -> {:error, refused()}
    end
  end

  defp login_session(user, device) do
    session = Identity.create_session(Repo, user.id, device)
    Identity.announce_login(session, device)
    session
  end

  # --- Подтверждение ---

  @doc "Варианты подтверждения действия: вызов для своих ключей."
  @spec confirm_options(User.t()) :: {:ok, request_options()} | {:error, Error.t()}
  def confirm_options(%User{id: user_id}) do
    with {:ok, config} <- enabled() do
      case passkey_ids(user_id) do
        [] ->
          {:error,
           Error.new(:failed_precondition, "У вас нет ключей доступа", reason: :no_passkeys)}

        ids ->
          {:ok, request_options(config, issue(:confirm, user_id), ids)}
      end
    end
  end

  @doc """
  Подтверждение ключом вместо пароля: свой ключ, вызов из `confirm_options/1`. `recover: true` —
  только ключ, которым можно восстанавливать доступ (смена пароля без текущего).
  """
  @spec confirm(non_neg_integer(), assertion(), keyword()) :: :ok | {:error, Error.t()}
  def confirm(user_id, assertion, opts \\ []) do
    with {:ok, config} <- enabled(),
         :ok <- redeem(assertion.challenge, :confirm, user_id),
         %Credential{user_id: ^user_id} = credential <- by_passkey_id(assertion.credential_id),
         true <- credential.can_recover or not Keyword.get(opts, :recover, false),
         :ok <- verify(config, :confirm, assertion, credential) do
      :ok
    else
      {:error, %Error{}} = error -> error
      _ -> {:error, refused()}
    end
  end

  @doc """
  Живой ли вызов ядра одного из назначений `purposes`: ответ ключа через ядро (Р334) пускает только
  варианты со своим вызовом. Вызов не тратится.
  """
  @spec live_challenge?(binary(), [:registration | :login | :confirm]) :: boolean()
  def live_challenge?(bytes, purposes) when is_binary(bytes) and is_list(purposes) do
    codes = Enum.map(purposes, &Map.fetch!(@purposes, &1))

    Repo.exists?(
      from c in "passkey_challenges",
        where:
          c.challenge_hash == ^Secret.hash(bytes) and c.purpose in ^codes and
            c.expires_at > ^DateTime.utc_now()
    )
  end

  @doc "Просроченные вызовы — уборка (`Kitsulan.Janitor`). Сколько удалено."
  @spec sweep() :: non_neg_integer()
  def sweep do
    {count, _} =
      Repo.delete_all(from c in "passkey_challenges", where: c.expires_at < ^DateTime.utc_now())

    count
  end

  # --- Внутреннее ---

  defp config do
    case Application.get_env(:kitsulan, :passkeys) do
      nil -> nil
      opts -> %{rp_id: Keyword.fetch!(opts, :rp_id), origins: Keyword.fetch!(opts, :origins)}
    end
  end

  defp enabled do
    case config() do
      nil ->
        {:error,
         Error.new(
           :failed_precondition,
           "Ключи доступа работают, когда у сервера есть имя в DNS, — не по IP-адресу",
           reason: :passkeys_unavailable
         )}

      config ->
        {:ok, config}
    end
  end

  defp request_options(config, challenge, allow),
    do: %{challenge: challenge, rp_id: config.rp_id, timeout_ms: @ttl_s * 1000, allow: allow}

  # Вызов: хеш, назначение, человек — в базе; сами байты — клиенту.
  defp issue(purpose, user_id, binding \\ nil) do
    bytes = :crypto.strong_rand_bytes(32)

    Repo.insert_all("passkey_challenges", [
      %{
        challenge_hash: Secret.hash(bytes),
        login_binding: binding,
        purpose: Map.fetch!(@purposes, purpose),
        user_id: user_id,
        expires_at: DateTime.add(DateTime.utc_now(), @ttl_s, :second)
      }
    ])

    bytes
  end

  # Вызов годится один раз: строка гаснет при первом ответе, верен он или нет.
  defp redeem(bytes, purpose, user_id, binding \\ nil) do
    query =
      from c in "passkey_challenges",
        where:
          c.challenge_hash == ^Secret.hash(bytes) and c.purpose == ^Map.fetch!(@purposes, purpose) and
            c.expires_at > ^DateTime.utc_now()

    query =
      if user_id,
        do: where(query, [c], c.user_id == ^user_id),
        else: where(query, [c], is_nil(c.user_id))

    query =
      if binding,
        do: where(query, [c], c.login_binding == ^binding),
        else: where(query, [c], is_nil(c.login_binding))

    case Repo.delete_all(query) do
      {1, _} ->
        :ok

      # Вызов истёк или потрачен. Вход без сессии — не впустили (UNAUTHENTICATED); регистрация и
      # подтверждение идут при живой сессии — ей 401 нельзя (`Kitsulan.Error`).
      {0, _} when purpose == :login ->
        {:error,
         Error.new(:unauthenticated, "Время на ключ вышло — попробуйте ещё раз",
           reason: :challenge_expired
         )}

      {0, _} ->
        {:error,
         Error.new(:failed_precondition, "Время на ключ вышло — попробуйте ещё раз",
           reason: :challenge_expired
         )}
    end
  end

  # Свой вызов ядра: байты — из базы через `redeem/3`; срок держит строка вызова.
  defp wax_challenge(:registration, config, bytes) do
    Wax.new_registration_challenge(
      origin: config.origins,
      rp_id: config.rp_id,
      user_verification: "required",
      attestation: "none",
      bytes: bytes,
      timeout: @ttl_s
    )
  end

  defp wax_challenge(_purpose, config, bytes) do
    Wax.new_authentication_challenge(
      origin: config.origins,
      rp_id: config.rp_id,
      user_verification: "required",
      bytes: bytes,
      timeout: @ttl_s
    )
  end

  defp verify(config, purpose, assertion, credential) do
    cose_key = cose_key(credential.public_key)

    with {:ok, auth_data} <-
           Wax.authenticate(
             assertion.credential_id,
             assertion.authenticator_data,
             assertion.signature,
             assertion.client_data_json,
             wax_challenge(purpose, config, assertion.challenge),
             [{credential.passkey_id, cose_key}]
           )
           |> refused(nil) do
      bump(credential, auth_data.sign_count)
    end
  end

  # Счётчик подписей: новый больше прежнего — иначе копия ключа. Ключи, что счётчика не ведут, шлют 0
  # всегда. Запись — условием `UPDATE`: два входа с одной подписью не пройдут оба.
  defp bump(credential, count) do
    query =
      if count == 0,
        do: from(c in Credential, where: c.id == ^credential.id and c.sign_count == 0),
        else: from(c in Credential, where: c.id == ^credential.id and c.sign_count < ^count)

    case Repo.update_all(query, set: [sign_count: count, last_used_at: DateTime.utc_now()]) do
      # Своим сессиям — новая отметка «использован» в списке ключей (`AccountSecurityUpdated`).
      {1, _} ->
        Identity.announce_security(credential.user_id)

      {0, _} ->
        {:error,
         Error.new(:permission_denied, "Ключ похож на копию — удалите его и добавьте снова")}
    end
  end

  # Открытый ключ хранится COSE в CBOR — байтами, как их прислал ключ (`authData` после id ключа, до
  # расширений): формат стандартный, читается не только BEAM. Ответ уже проверил `Wax.register/3`.
  defp raw_cose_key(attestation_object) do
    {:ok, %{"authData" => %CBOR.Tag{tag: :bytes, value: auth_data}}, ""} =
      CBOR.decode(attestation_object)

    <<_rp_hash::binary-size(32), _flags, _count::32, _aaguid::binary-size(16), length::16,
      _id::binary-size(length), rest::binary>> = auth_data

    {:ok, _key, extensions} = CBOR.decode(rest)
    binary_part(rest, 0, byte_size(rest) - byte_size(extensions))
  end

  # COSE для `wax_`: байтовые строки CBOR — двоичными.
  defp cose_key(raw) do
    {:ok, key, ""} = CBOR.decode(raw)

    Map.new(key, fn
      {label, %CBOR.Tag{tag: :bytes, value: bytes}} -> {label, bytes}
      pair -> pair
    end)
  end

  defp same_user_handle(_credential, ""), do: :ok
  defp same_user_handle(%Credential{user_id: user_id}, <<user_id::64>>), do: :ok
  defp same_user_handle(_credential, _handle), do: :error

  defp by_passkey_id(id),
    do: Repo.one(from c in Credential, where: c.kind == :passkey and c.passkey_id == ^id)

  defp passkey_ids(user_id) do
    Repo.all(
      from c in Credential,
        where: c.user_id == ^user_id and c.kind == :passkey,
        order_by: c.id,
        select: c.passkey_id
    )
  end

  # Имя ключа даёт человек: своего по умолчанию ядро не придумывает — в базе не должно быть текста на
  # языке сервера (Р318).
  defp check_label(label) do
    label = String.trim(label || "")

    cond do
      label == "" ->
        {:error, Error.invalid("label", "имя ключа: обязательно", reason: :required)}

      String.length(label) <= @max_label ->
        {:ok, label}

      true ->
        {:error,
         Error.invalid("label", "имя ключа: не длиннее #{@max_label} символов",
           reason: :too_long,
           params: %{max: @max_label, unit: :chars}
         )}
    end
  end

  defp refused(result, message) do
    case result do
      {:ok, _} = ok ->
        ok

      {:error, %Error{}} = error ->
        error

      # Почему ключ не прошёл — в журнал: человеку хватит «не подошёл», администратору — нет.
      {:error, exception} when is_binary(message) ->
        Logger.info("passkey: регистрация отклонена — #{Exception.message(exception)}")
        {:error, Error.invalid("attestation_object", message, reason: :bad_format)}

      {:error, exception} ->
        Logger.info("passkey: ответ ключа отклонён — #{Exception.message(exception)}")
        {:error, refused()}
    end
  end

  defp refused, do: Error.new(:unauthenticated, "Ключ не подошёл", reason: :passkey_refused)
  defp not_found, do: Error.new(:not_found, "ключ не найден")
end
