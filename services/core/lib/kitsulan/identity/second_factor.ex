defmodule Kitsulan.Identity.SecondFactor do
  @moduledoc """
  Второй шаг входа — код из приложения-аутентификатора (Ш5.5а, Р153; алгоритм — `Kitsulan.Identity.Totp`).

  - **Включение** — по желанию человека: секрет создаёт клиент (П8), ядро проверяет длину и первый
    код, повторно подтверждает паролем и выдаёт новые коды восстановления (П9). Секрет лежит открыто в
    строке способа входа (`credentials`, вид `:totp`), как ключ инстанса: хешем код не проверить.
  - **Вход** — после верного пароля `Kitsulan.Identity.login/3` отдаёт билет: человек, устройство,
    когда сменён пароль, срок 5 минут; подписан ключом инстанса с приставкой назначения. Второй шаг
    принимает код из приложения или свой код восстановления (П10).
  - **Повтор и перебор.** Принятый шаг запоминается атомарно: тот же код второй раз не проходит,
    даже двумя запросами разом. Неверные коды подряд — пауза, как у пароля, но своя (Р151).
  - **Выключение** — тем же кодом (П10); код сброса от администратора снимает TOTP сам (П11).
  """

  import Ecto.Query

  alias Kitsulan.{Audit, Error, Identity, Repo, Snowflake}
  alias Kitsulan.Identity.{Attempts, Credential, Totp, User}
  alias Kitsulan.Instance.Key

  @ticket_ttl_s 300
  @ticket_version 1
  # Приставка назначения: подпись билета ключом инстанса не спутать с подписью паспорта.
  @ticket_context "kitsulan.login-ticket.v1\0"

  @typedoc "Билет второго шага для клиента."
  @type challenge :: %{ticket: String.t(), expires_at: DateTime.t()}

  @typedoc "Открытый билет."
  @type opened :: %{
          user_id: non_neg_integer(),
          device: Identity.device_attrs(),
          password_changed_us: integer()
        }

  @doc "Включён ли у человека вход с кодом из приложения."
  @spec enabled?(non_neg_integer()) :: boolean()
  def enabled?(user_id),
    do: Repo.exists?(from c in Credential, where: c.user_id == ^user_id and c.kind == :totp)

  @doc "Строка TOTP человека или `nil`."
  @spec credential(non_neg_integer()) :: Credential.t() | nil
  def credential(user_id), do: Repo.get_by(Credential, user_id: user_id, kind: :totp)

  # --- Билет ---

  @doc "Билет второго шага после верного пароля (`password` — строка пароля человека)."
  @spec challenge(Credential.t(), Identity.device_attrs()) :: challenge()
  def challenge(%Credential{user_id: user_id} = password, device) do
    expires_at = DateTime.add(DateTime.utc_now(), @ticket_ttl_s, :second)

    payload =
      :erlang.term_to_binary(
        {@ticket_version, user_id, DateTime.to_unix(expires_at), device.name, device.client_kind,
         device.client_version, changed_us(password)}
      )

    signature = Key.sign([@ticket_context, payload])

    ticket =
      Base.url_encode64(payload, padding: false) <>
        "." <> Base.url_encode64(signature, padding: false)

    %{ticket: ticket, expires_at: expires_at}
  end

  @doc "Открыть билет: подпись ключа инстанса и срок."
  @spec open_ticket(String.t()) :: {:ok, opened()} | :error
  def open_ticket(ticket) do
    with [encoded, encoded_signature] <- String.split(ticket, ".", parts: 2),
         {:ok, payload} <- Base.url_decode64(encoded, padding: false),
         {:ok, signature} <- Base.url_decode64(encoded_signature, padding: false),
         true <-
           :crypto.verify(:eddsa, :none, [@ticket_context, payload], signature, [
             Key.public_key(),
             :ed25519
           ]),
         {@ticket_version, user_id, expires_s, name, kind, version, changed_us} <-
           :erlang.binary_to_term(payload, [:safe]),
         true <- expires_s > System.os_time(:second) do
      {:ok,
       %{
         user_id: user_id,
         device: %{name: name, client_kind: kind, client_version: version},
         password_changed_us: changed_us
       }}
    else
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  end

  @doc "Пароль не меняли с выдачи билета: сменили — билет гаснет."
  @spec same_password?(opened(), Credential.t()) :: boolean()
  def same_password?(%{password_changed_us: changed_us}, password),
    do: changed_us == changed_us(password)

  @doc "Ошибка для истёкшего или чужого билета: войти заново."
  @spec stale_ticket() :: Error.t()
  def stale_ticket,
    do:
      Error.new(:unauthenticated, "Время на ввод кода вышло — войдите снова",
        reason: :login_ticket_stale
      )

  defp changed_us(%Credential{secret_changed_at: nil}), do: 0
  defp changed_us(%Credential{secret_changed_at: at}), do: DateTime.to_unix(at, :microsecond)

  # --- Код ---

  @doc """
  Проверить код человека с включённым TOTP: код из приложения (шаг новее принятого) или свой код
  восстановления (П10). Неверный — неудача подряд и, с десятой, пауза. Ошибку неверного кода строит
  вызывающий: без сессии (второй шаг входа) это UNAUTHENTICATED, с сессией — PERMISSION_DENIED у
  поля `code` (`Kitsulan.Error`).
  """
  @spec check_code(Credential.t(), String.t()) :: :ok | {:error, Error.t() | :wrong_code}
  def check_code(%Credential{kind: :totp} = totp, code) do
    cond do
      Attempts.paused_ms(totp) > 0 ->
        {:error, Attempts.paused_error(totp)}

      accept_totp(totp, code) == :ok or accept_recovery_code(totp.user_id, code) == :ok ->
        Repo.update_all(from(c in Credential, where: c.id == ^totp.id),
          set: [last_used_at: DateTime.utc_now(), failed_attempts: 0, locked_until: nil]
        )

        :ok

      true ->
        Attempts.count_failure(totp)
        {:error, :wrong_code}
    end
  end

  # Шаг запоминается условием `UPDATE … WHERE шаг новее`: из двух запросов с одним кодом пройдёт один.
  defp accept_totp(totp, code) do
    with {:ok, secret} <- Totp.decode_secret(totp.secret),
         {:ok, step} <- Totp.verify(secret, code, totp.totp_step),
         {1, _} <-
           Repo.update_all(
             from(c in Credential,
               where: c.id == ^totp.id and (is_nil(c.totp_step) or c.totp_step < ^step)
             ),
             set: [totp_step: step]
           ) do
      :ok
    else
      _ -> :error
    end
  end

  defp accept_recovery_code(user_id, code) do
    case Identity.spend_recovery_code(Repo, user_id, code, :own) do
      {:ok, :own} -> :ok
      _ -> :error
    end
  end

  # --- Включить и выключить ---

  @doc """
  Включить (П8, П9): секрет — 160 бит в base32, `code` — текущий код с этим секретом, пароль или
  ключ (Ш5.5) — повторное подтверждение. Ответ — новые коды восстановления; старые гаснут.
  """
  @spec enable(User.t(), String.t(), String.t(), Identity.proof()) ::
          {:ok, [String.t()]} | {:error, Error.t()}
  def enable(%User{id: user_id}, secret_base32, code, proof) do
    with :ok <- Identity.confirm(user_id, proof),
         :ok <- if(enabled?(user_id), do: {:error, already_enabled()}, else: :ok),
         {:ok, secret} <- decode(secret_base32),
         {:ok, step} <- first_code(secret, code) do
      now = DateTime.utc_now()

      row = %{
        id: Snowflake.next_id(),
        user_id: user_id,
        kind: :totp,
        secret: Totp.encode_secret(secret),
        label: "",
        can_login: false,
        can_recover: false,
        totp_step: step,
        failed_attempts: 0,
        secret_changed_at: now,
        last_used_at: now,
        inserted_at: now,
        updated_at: now
      }

      # Один TOTP на человека — частичный уникальный индекс: из двух включений разом пройдёт одно.
      Repo.transaction(fn repo ->
        case repo.insert_all(Credential, [row],
               on_conflict: :nothing,
               conflict_target: {:unsafe_fragment, "(user_id) WHERE kind = 5"}
             ) do
          {1, _} -> Identity.replace_recovery_codes(repo, user_id)
          {0, _} -> repo.rollback(already_enabled())
        end
      end)
      |> tap(fn result -> if match?({:ok, _}, result), do: announce(user_id) end)
    end
  end

  @doc "Выключить: код из приложения или свой код восстановления (П10)."
  @spec disable(User.t(), String.t()) :: :ok | {:error, Error.t()}
  def disable(%User{id: user_id}, code) do
    case credential(user_id) do
      nil ->
        {:error, Error.new(:not_found, "вход с кодом из приложения не включён")}

      totp ->
        case check_code(totp, code) do
          :ok ->
            Repo.delete_all(from c in Credential, where: c.id == ^totp.id)
            announce(user_id)

          # Сессия цела — не подошёл код у поля запроса.
          {:error, :wrong_code} ->
            {:error,
             Error.new(:permission_denied, "Неверный код",
               reason: :wrong_code,
               field_violations: [Error.violation("code", "Неверный код", reason: :wrong)]
             )}

          {:error, %Error{}} = error ->
            error
        end
    end
  end

  @doc """
  Сказать своим сессиям человека, что TOTP включили или выключили (`AccountSecurityUpdated`,
  `Kitsulan.Identity.announce_security/1`). После транзакции: `remove/3` зовёт её вызывающий, когда
  транзакция прошла.
  """
  @spec announce(non_neg_integer()) :: :ok
  def announce(user_id), do: Identity.announce_security(user_id)

  @doc """
  Снять TOTP без кода — в транзакции вызывающего: код сброса от администратора (П11). Снятое — в
  журнал инстанса. Сколько строк убрано (0 — TOTP не было).
  """
  @spec remove(Ecto.Repo.t() | module(), non_neg_integer(), :admin_code) :: non_neg_integer()
  def remove(repo, user_id, :admin_code) do
    case repo.delete_all(from c in Credential, where: c.user_id == ^user_id and c.kind == :totp) do
      {0, _} ->
        0

      {count, _} ->
        Audit.instance!(repo, {:rpc, user_id}, %{
          kind: "user.totp_remove",
          target_kind: "user",
          target_id: user_id,
          reason: "код сброса от администратора",
          changes: %{"totp" => [true, false]}
        })

        count
    end
  end

  defp decode(secret_base32) do
    case Totp.decode_secret(secret_base32) do
      {:ok, secret} ->
        {:ok, secret}

      :error ->
        {:error, Error.invalid("secret", "секрет — 160 бит в base32", reason: :bad_format)}
    end
  end

  defp first_code(secret, code) do
    case Totp.verify(secret, code, nil) do
      {:ok, step} ->
        {:ok, step}

      :error ->
        {:error,
         Error.invalid("code", "код не подошёл — проверьте время на телефоне", reason: :wrong)}
    end
  end

  defp already_enabled,
    do:
      Error.new(:already_exists, "вход с кодом из приложения уже включён", reason: :totp_enabled)
end
