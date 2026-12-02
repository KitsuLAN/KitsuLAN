defmodule KitsulanWeb.Connect do
  @moduledoc """
  Сервер протокола Connect для команд ядра (Р24, docs/contracts/transport.md
  § 1): только unary-вызовы, кодек `proto`. Подключается в роутере:

      forward "/rpc", KitsulanWeb.Connect, services: [KitsulanWeb.Rpc.IdentityService]

  Запрос: `POST /rpc/<пакет>.<Сервис>/<Метод>`, `Content-Type:
  application/proto`. Успех — `200` и сообщение ответа. Ошибка — конверт
  Connect в JSON, в `details` — `kitsulan.common.v1.Error` в бинарном виде,
  за ним — `Kitsulan.Error.details`, если есть.

  Чего нет: потоковых вызовов (события идут по шлюзу), `GET` для
  `NO_SIDE_EFFECTS`, сжатия тела. Такой запрос получает ошибку протокола.
  """

  @behaviour Plug

  import Plug.Conn

  alias Kitsulan.{Error, Idempotency, Identity, Secret}
  alias Kitsulan.Common.V1, as: Common
  alias KitsulanWeb.Connect.Context
  alias KitsulanWeb.Rpc.Limits
  alias KitsulanWeb.NumberRange

  @max_body_bytes 1024 * 1024
  @error_type "kitsulan.common.v1.Error"

  # Код домена → {код Connect, HTTP, common.v1.ErrorCode}.
  @codes %{
    invalid_argument: {"invalid_argument", 400, :ERROR_CODE_INVALID_ARGUMENT},
    limit_exceeded: {"failed_precondition", 400, :ERROR_CODE_LIMIT_EXCEEDED},
    failed_precondition: {"failed_precondition", 400, :ERROR_CODE_FAILED_PRECONDITION},
    unauthenticated: {"unauthenticated", 401, :ERROR_CODE_UNAUTHENTICATED},
    permission_denied: {"permission_denied", 403, :ERROR_CODE_PERMISSION_DENIED},
    not_found: {"not_found", 404, :ERROR_CODE_NOT_FOUND},
    already_exists: {"already_exists", 409, :ERROR_CODE_ALREADY_EXISTS},
    conflict: {"aborted", 409, :ERROR_CODE_CONFLICT},
    rate_limited: {"resource_exhausted", 429, :ERROR_CODE_RATE_LIMITED},
    internal: {"internal", 500, :ERROR_CODE_INTERNAL},
    unavailable: {"unavailable", 503, :ERROR_CODE_UNAVAILABLE}
  }

  @scopes %{
    command: :RATE_LIMIT_SCOPE_COMMAND,
    channel: :RATE_LIMIT_SCOPE_CHANNEL,
    client: :RATE_LIMIT_SCOPE_CLIENT
  }

  @impl true
  def init(opts) do
    opts |> Keyword.fetch!(:services) |> Map.new(&{&1.__connect_service__(), &1})
  end

  @impl true
  def call(%Plug.Conn{path_info: [service, method]} = conn, services) do
    with {:ok, module} <- Map.fetch(services, service),
         {:ok, rpc} <- module.__connect_rpc__(method) do
      serve(conn, module, rpc, service <> "/" <> method)
    else
      :error -> protocol_error(conn, 404, "unimplemented", "нет процедуры /#{service}/#{method}")
    end
  end

  def call(conn, _services), do: protocol_error(conn, 404, "unimplemented", "нет такой процедуры")

  defp serve(conn, module, rpc, procedure) do
    with :ok <- check_method(conn),
         :ok <- check_content_type(conn),
         :ok <- check_encoding(conn),
         {:ok, body, conn} <- read_whole_body(conn),
         {:ok, request} <- decode(rpc.request, body),
         {:ok, context} <- authenticate(conn, rpc) do
      conn
      |> execute(module, rpc, request, context, procedure, body)
      |> respond(conn, rpc)
    else
      {:protocol, status, code, message} -> protocol_error(conn, status, code, message)
      {:error, %Error{} = error} -> domain_error(conn, error)
    end
  end

  # --- Проверки протокола ---

  defp check_method(%Plug.Conn{method: "POST"}), do: :ok
  defp check_method(_conn), do: {:protocol, 405, "unimplemented", "поддерживается только POST"}

  defp check_content_type(conn) do
    case get_req_header(conn, "content-type") do
      ["application/proto" <> _] -> :ok
      _ -> {:protocol, 415, "internal", "поддерживается только Content-Type: application/proto"}
    end
  end

  defp check_encoding(conn) do
    case get_req_header(conn, "content-encoding") do
      [] -> :ok
      ["identity"] -> :ok
      _ -> {:protocol, 501, "unimplemented", "сжатие тела не поддерживается"}
    end
  end

  defp read_whole_body(conn) do
    case read_body(conn, length: @max_body_bytes) do
      {:ok, body, conn} ->
        {:ok, body, conn}

      {:more, _partial, _conn} ->
        {:protocol, 413, "resource_exhausted", "тело больше 1 МиБ"}

      {:error, reason} ->
        {:protocol, 400, "invalid_argument", "тело не прочиталось: #{inspect(reason)}"}
    end
  end

  defp decode(module, body) do
    request = module.decode(body)

    case NumberRange.check(request) do
      :ok -> {:ok, request}
      {:error, path} -> {:error, Error.invalid(path, "число больше 2^63−1")}
    end
  rescue
    Protobuf.DecodeError ->
      {:protocol, 400, "invalid_argument", "сообщение запроса не разобралось"}
  end

  # --- Сессия ---

  defp authenticate(conn, rpc) do
    context = %Context{remote_ip: conn.remote_ip |> :inet.ntoa() |> to_string()}

    case {rpc.auth, bearer_token(conn)} do
      {:none, _token} ->
        {:ok, context}

      {_auth, nil} ->
        {:error, Error.new(:unauthenticated, "нужна сессия: Authorization: Bearer <токен>")}

      {auth, token} ->
        case Identity.authenticate(token) do
          {:ok, %{user: user, device: device}} ->
            with :ok <- authorize(auth, user), do: {:ok, %{context | user: user, device: device}}

          :error ->
            {:error, Error.new(:unauthenticated, "сессия недействительна")}
        end
    end
  end

  @doc """
  Можно ли этому пользователю команду с таким `auth` (`rpc ..., auth:`): общая
  проверка для вызова по HTTP и мутации по шлюзу (Ш5.4а).
  """
  @spec authorize(:none | :required | :admin, Kitsulan.Identity.User.t()) ::
          :ok | {:error, Error.t()}
  def authorize(:admin, user) do
    cond do
      not Identity.admin?(user) ->
        {:error, Error.new(:permission_denied, "только администратор инстанса")}

      # «Администратору — обязательно» (Ш5.5а, П12): вход и обычная работа остаются, админ-команды —
      # после включения кода из приложения; `kitsulan-admin` на сервере не затронут.
      Kitsulan.Instance.settings().admin_totp_required and
          not Identity.SecondFactor.enabled?(user.id) ->
        {:error,
         Error.new(
           :permission_denied,
           "администратору сервера нужен вход с кодом из приложения — включите его в настройках безопасности"
         )}

      true ->
        :ok
    end
  end

  def authorize(_auth, _user), do: :ok

  defp bearer_token(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _ -> nil
    end
  end

  # --- Выполнение и идемпотентность ---

  defp execute(conn, module, rpc, request, context, procedure, body) do
    key = if rpc.idempotency_key, do: idempotency_key(conn)

    # Предел изменяющих команд человека (Р150) — тот же, что у мутаций.
    with :ok <- command_limit(rpc, context) do
      if key && context.user do
        execute_once(module, rpc, request, context, procedure, body, key)
      else
        apply(module, rpc.function, [request, context])
      end
    end
  end

  defp command_limit(_rpc, %Context{user: nil}), do: :ok
  defp command_limit(rpc, %Context{user: user}), do: Limits.command(rpc.limit, user.id)

  defp execute_once(module, rpc, request, context, procedure, body, key) do
    user_id = context.user.id

    case Idempotency.claim(user_id, key, procedure, Secret.hash([procedure, 0, body])) do
      :claimed ->
        case apply(module, rpc.function, [request, context]) do
          {:ok, response} ->
            encoded = rpc.response.encode(response)
            Idempotency.complete(user_id, key, encoded)
            {:encoded, encoded}

          {:error, _} = error ->
            Idempotency.release(user_id, key)
            error
        end

      {:replay, encoded} ->
        {:encoded, encoded}

      :in_progress ->
        {:error,
         Error.new(:conflict, "запрос с этим Idempotency-Key ещё выполняется",
           retry_after_ms: 1_000
         )}

      :mismatch ->
        {:error, Error.invalid("Idempotency-Key", "ключ уже использован с другим запросом")}
    end
  end

  defp idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [key] when byte_size(key) in 16..128 -> key
      _ -> nil
    end
  end

  # --- Ответ ---

  defp respond({:ok, response}, conn, rpc),
    do: respond({:encoded, rpc.response.encode(response)}, conn, rpc)

  defp respond({:encoded, encoded}, conn, _rpc) do
    conn
    |> put_resp_content_type("application/proto", nil)
    |> send_resp(200, encoded)
  end

  defp respond({:error, %Error{} = error}, conn, _rpc), do: domain_error(conn, error)

  @doc "Ошибка ядра → `common.v1.Error` контракта: в Connect и в ответе мутации шлюза."
  @spec error_proto(Error.t()) :: Common.Error.t()
  def error_proto(%Error{} = error) do
    {_code, _status, proto_code} = Map.fetch!(@codes, error.code)

    %Common.Error{
      code: proto_code,
      message: error.message,
      field_violations:
        for(
          {field, description} <- error.field_violations,
          do: %Common.FieldViolation{field: field, description: description}
        ),
      retry_after_ms: error.retry_after_ms,
      rate_limit_scope: Map.get(@scopes, error.rate_limit_scope, :RATE_LIMIT_SCOPE_UNSPECIFIED),
      rate_limit_scope_id: error.rate_limit_scope_id
    }
  end

  defp domain_error(conn, %Error{} = error) do
    {code, status, _proto_code} = Map.fetch!(@codes, error.code)
    detail = Common.Error.encode(error_proto(error))

    conn
    |> maybe_retry_after(error)
    |> send_json(status, %{
      code: code,
      message: error.message,
      details: [
        %{type: @error_type, value: Base.encode64(detail, padding: false)}
        | Enum.map(error.details, &extra_detail/1)
      ]
    })
  end

  defp extra_detail(%module{} = message),
    do: %{type: module.full_name(), value: Base.encode64(module.encode(message), padding: false)}

  defp protocol_error(conn, status, code, message) do
    send_json(conn, status, %{code: code, message: message})
  end

  defp maybe_retry_after(conn, %Error{code: :rate_limited, retry_after_ms: ms}) when ms > 0 do
    put_resp_header(conn, "retry-after", Integer.to_string(div(ms + 999, 1000)))
  end

  defp maybe_retry_after(conn, _error), do: conn

  defp send_json(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(body))
  end
end
