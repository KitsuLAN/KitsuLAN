defmodule Kitsulan.Identity.PasskeyRelays do
  @moduledoc """
  Ответ ключа через ядро (Р334, мост WebAuthn Р331): ключ спрашивает браузер любого устройства на
  странице `/passkey?relay=<код>`, ответ забирает приложение, у которого в окне ключа нет.

  1. Приложение просит (`start/5`): вид (`:get` — вход или подтверждение, `:create` — новый ключ),
     варианты ключа и кто просит. Вызов в вариантах — живой вызов ядра нужного назначения: чужие
     варианты через ядро не перешлёшь. Код из 12 знаков и секрет опроса, срок 5 минут.
  2. Страница смотрит (`view/2`) варианты и кто просит — не больше трёх раз на код; совпал ли адрес
     страницы с адресом просьбы — для предупреждения.
  3. Страница отвечает (`complete/4`): вид ответа — вид просьбы, вызов — вызов просьбы; ответ один.
  4. Приложение опрашивает (`poll/2`) с секретом; ответ отдаётся один раз — строка гаснет.

  Подпись ключа здесь не проверяется: приложение отдаёт ответ в обычную команду (`LoginWithPasskey`,
  `RegisterPasskey`, подтверждение) — она проверит и вызов, и ключ. Варианты и ответ хранятся
  сообщениями контракта в двоичном виде: их кодирует и разбирает слой команд.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Identity, Repo, Secret}
  alias Kitsulan.Identity.{PasskeyRelay, Passkeys, ShortCode}

  @ttl_s 300
  @max_lookups 3

  @typedoc "`:get` — вход или подтверждение, `:create` — новый ключ."
  @type kind :: :get | :create

  @typedoc "Что видит приложение."
  @type started :: %{code: String.t(), poll_secret: String.t(), expires_at: DateTime.t()}

  @doc """
  Приложение просит ответ ключа. `challenge` — вызов из `options` (сообщение контракта в двоичном
  виде): живой вызов ядра — иначе FAILED_PRECONDITION, как у истёкшего вызова.
  """
  @spec start(kind(), binary(), binary(), Identity.device_attrs(), String.t()) ::
          {:ok, started()} | {:error, Error.t()}
  def start(kind, challenge, options, device, remote_ip) when kind in [:get, :create] do
    if Passkeys.live_challenge?(challenge, purposes(kind)) do
      code = ShortCode.new()
      poll_secret = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
      now = DateTime.utc_now()
      expires_at = DateTime.add(now, @ttl_s, :second)

      Repo.insert!(%PasskeyRelay{
        code_hash: Secret.hash(code),
        poll_secret_hash: Secret.hash(poll_secret),
        kind: kind,
        challenge_hash: Secret.hash(challenge),
        options: options,
        device_name: String.slice(device.name, 0, 64),
        client_kind: device.client_kind,
        client_version: String.slice(device.client_version, 0, 32),
        remote_ip: remote_ip,
        expires_at: expires_at,
        inserted_at: now
      })

      {:ok, %{code: code, poll_secret: poll_secret, expires_at: expires_at}}
    else
      {:error,
       Error.new(:failed_precondition, "Время на ключ вышло — попробуйте ещё раз",
         reason: :challenge_expired
       )}
    end
  end

  @doc """
  Опрос приложения. Ответ есть — `{:done, вид, ответ}` один раз: строка гаснет. Неверный секрет —
  `:expired`, как и неизвестный код: по ответу не узнать, есть ли такой код.
  """
  @spec poll(String.t(), String.t()) :: :pending | :expired | {:done, kind(), binary()}
  def poll(code, poll_secret) do
    with {:ok, hash} <- ShortCode.hash(code),
         %PasskeyRelay{} = row <- live(hash),
         true <- Plug.Crypto.secure_compare(row.poll_secret_hash, Secret.hash(poll_secret)) do
      if is_nil(row.response), do: :pending, else: redeem(row)
    else
      _ -> :expired
    end
  end

  @doc """
  Ждёт ли код ответа — для короткой ссылки `/d/<код>` (Р340): срок не вышел, ответа нет. Просмотров
  не тратит: их считает страница ключа.
  """
  @spec waiting?(String.t()) :: boolean()
  def waiting?(code) do
    with {:ok, hash} <- ShortCode.hash(code),
         %PasskeyRelay{response: nil} <- live(hash) do
      true
    else
      _ -> false
    end
  end

  @doc "Приложение передумало: просьба гаснет. Неверный секрет или кода нет — тоже `:ok`."
  @spec cancel(String.t(), String.t()) :: :ok
  def cancel(code, poll_secret) do
    with {:ok, hash} <- ShortCode.hash(code) do
      Repo.delete_all(
        from r in PasskeyRelay,
          where: r.code_hash == ^hash and r.poll_secret_hash == ^Secret.hash(poll_secret)
      )
    end

    :ok
  end

  @doc """
  Варианты и кто просит — странице с адресом `remote_ip`; второе в ответе — совпал ли он с адресом
  просьбы. Нет кода, срок вышел, ответ уже есть или сведения смотрели трижды — NOT_FOUND.
  """
  @spec view(String.t(), String.t()) :: {:ok, PasskeyRelay.t(), boolean()} | {:error, Error.t()}
  def view(code, remote_ip) do
    with {:ok, hash} <- ShortCode.hash(code),
         {1, [row]} <-
           Repo.update_all(
             from(r in PasskeyRelay,
               where:
                 r.code_hash == ^hash and is_nil(r.response) and
                   r.expires_at > ^DateTime.utc_now() and r.lookups < @max_lookups,
               select: r
             ),
             inc: [lookups: 1]
           ) do
      {:ok, row, row.remote_ip == remote_ip}
    else
      _ -> {:error, not_found()}
    end
  end

  @doc """
  Ответ ключа: `kind` — его вид, `challenge` — вызов в нём, `response` — сообщение контракта в
  двоичном виде. Не тот вид или не тот вызов — INVALID_ARGUMENT; нет кода, срок вышел или ответ уже
  есть — NOT_FOUND.
  """
  @spec complete(String.t(), kind(), binary(), binary()) :: :ok | {:error, Error.t()}
  def complete(code, kind, challenge, response) do
    with {:ok, hash} <- ShortCode.hash(code),
         %PasskeyRelay{response: nil} = row <- live(hash),
         :ok <- matches(row, kind, challenge),
         {1, _} <-
           Repo.update_all(
             from(r in PasskeyRelay, where: r.code_hash == ^hash and is_nil(r.response)),
             set: [response: response]
           ) do
      :ok
    else
      {:error, %Error{}} = error -> error
      _ -> {:error, not_found()}
    end
  end

  @doc "Просроченные просьбы — уборка (`Kitsulan.Janitor`). Сколько удалено."
  @spec sweep() :: non_neg_integer()
  def sweep do
    {count, _} =
      Repo.delete_all(from r in PasskeyRelay, where: r.expires_at < ^DateTime.utc_now())

    count
  end

  # --- Внутреннее ---

  defp purposes(:get), do: [:login, :confirm]
  defp purposes(:create), do: [:registration]

  defp matches(%PasskeyRelay{kind: kind} = row, kind, challenge) do
    if Plug.Crypto.secure_compare(row.challenge_hash, Secret.hash(challenge)),
      do: :ok,
      else:
        {:error, Error.invalid("response.challenge", "Ответ не на этот вызов", reason: :wrong)}
  end

  defp matches(_row, _kind, _challenge),
    do: {:error, Error.invalid("response", "Ответ ключа не того вида", reason: :wrong)}

  # Ответ — один раз: строка гаснет; второй опрос получит `:expired`.
  defp redeem(row) do
    case Repo.delete_all(
           from r in PasskeyRelay,
             where: r.code_hash == ^row.code_hash and not is_nil(r.response)
         ) do
      {1, _} -> {:done, row.kind, row.response}
      _ -> :expired
    end
  end

  defp live(hash) do
    Repo.one(
      from r in PasskeyRelay, where: r.code_hash == ^hash and r.expires_at > ^DateTime.utc_now()
    )
  end

  defp not_found, do: Error.new(:not_found, "Код не найден или срок вышел — попросите новый")
end
