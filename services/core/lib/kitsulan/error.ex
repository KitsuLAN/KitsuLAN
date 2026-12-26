defmodule Kitsulan.Error do
  @moduledoc """
  Ошибка домена ядра: контексты возвращают `{:error, %Kitsulan.Error{}}` и о транспорте не знают.
  К контракту (`common.v1.Error`) её приводит `KitsulanWeb.Connect.error_proto/1`: в конверт ошибки
  Connect для вызова по HTTP и в `MutationResult.error` для мутации по шлюзу. Таблица «код → Connect →
  HTTP» — `KitsulanWeb.Connect` (`@codes`) и `docs/contracts/transport.md` § 1.

  Ошибка говорит на двух уровнях. **Код** — что клиенту делать: повторить, войти заново, исправить
  поле, перечитать, показать (таблица ниже). **Причина** — почему, точнее кода: по ней клиент строит
  свой текст на языке интерфейса. Каталог причин — `ErrorReason` и `FieldReason` в
  `proto/kitsulan/common/v1/common.proto`; здесь те же значения атомами (`reasons/0`,
  `field_reasons/0`), сверку держит тест.

  ## Поля

  * `code` — что случилось, одним словом (таблица ниже).
  * `message` — текст по-русски для человека: что не так и, если можно, что сделать («сначала
    передайте или удалите свои сообщества»). Клиент показывает его, когда своего текста для причины не
    знает. Технические подробности — в журнал (`Logger`), не сюда.
  * `reason` — почему (`reasons/0`); `nil` — хватает кода и текста. У кодов `:failed_precondition`,
    `:limit_exceeded`, `:rate_limited`, `:conflict` и `:already_exists` причина обязательна (`new/3`
    без неё падает): под одним кодом там разные случаи, и клиенту их не различить по тексту.
  * `params` — значения для текста причины: `%{max: 4000}`; ключи — у каждой причины в
    `common.proto`. Значения приводятся к строкам.
  * `field_violations` — `[%Kitsulan.Error.Violation{}]`: какое поле запроса не годится и почему.
    Поле — имя из `.proto` в snake_case, вложенное — через точку, элемент списка — номером
    (`"overwrite.allow"`, `"attachments.0.blake3"`); клиент ставит описание у этого поля формы.
    Подтверждение действия (пароль, код, ключ) — тоже нарушение у своего поля: `"password"`,
    `"code"`, `"passkey"` с причиной `:wrong`. Создавать — `violation/3`; `new/3` принимает и пары
    `{поле, описание}`.
  * `retry_after_ms`, `rate_limit_scope`, `rate_limit_scope_id` — у `:rate_limited` (и у `:conflict`
    для ещё выполняющегося `Idempotency-Key`): когда повторить и что именно ограничено — команда,
    канал (медленный режим, id канала) или весь клиент.
  * `request_id` — у `:internal`: id запроса в журнале. Ставит транспорт (`KitsulanWeb.Connect`), он же
    пишет ошибку в журнал с этим id; человек называет его администратору.
  * `details` — сообщения Protobuf сверх `common.v1.Error`, когда причину нужно разобрать по частям
    (`identity.v1.AccountDeletionBlocked` — какие сообщества мешают удалению). Кладёт их слой RPC:
    контексты о контракте не знают. Едут и в конверте Connect, и в ответе мутации
    (`MutationResult.details`).

  ## Какой код брать

  | Код | Connect, HTTP | Когда | Не путать |
  |---|---|---|---|
  | `:invalid_argument` | `invalid_argument`, 400 | Запрос не разобрался или нарушает правила полей: длина, формат, пустое, число больше 2^63−1. Почти всегда с нарушениями полей — `invalid/3`. | Верный запрос, которому мешает состояние, — `:failed_precondition`. |
  | `:limit_exceeded` | `failed_precondition`, 400 | Предел инстанса: длина сообщения, число гильдий у человека, реакций у сообщения, закрепов в канале, размер файла, квота. | Частота — `:rate_limited`. |
  | `:failed_precondition` | `failed_precondition`, 400 | Действие невозможно в нынешнем состоянии, и повтор того же запроса не поможет: возможность выключена на инстансе (вложения, публичные файлы, ключи по IP), не выполнено условие (нет ни одного ключа, человек владеет сообществами, он последний администратор, администратору нужен код из приложения), вызов ключа при регистрации или подтверждении истёк либо потрачен, копии файла уже нет. Клиент сам не повторяет. | Изменение между чтением и записью — `:conflict`; временный сбой — `:unavailable`; нет прав у человека — `:permission_denied`. |
  | `:unauthenticated` | `unauthenticated`, 401 | Нет действующей сессии или токен не подошёл. Команда входа без сессии не может впустить по присланному: неверные пароль, код второго шага, код восстановления, ключ; негодный, истёкший или потраченный билет второго шага и вызов ключа. | **Никогда при живой сессии**: клиент считает 401 погасшей сессией. Неверное подтверждение действия (пароль, код, ключ) у вошедшего — `:permission_denied` с нарушением у поля. |
  | `:permission_denied` | `permission_denied`, 403 | Сессия есть, а права нет: роль в сообществе, только администратору инстанса, чужой ресурс, который человек видит. Не подошло подтверждение действия — с нарушением у поля (`"password"`, `"code"`, `"passkey"`). | Ресурс, о существовании которого человек знать не должен, — `:not_found`; выключенная возможность инстанса или невыполненное условие — `:failed_precondition`. |
  | `:not_found` | `not_found`, 404 | Сущности нет или она человеку не видна: ответ одинаковый, чтобы не выдать её существование (чужой канал, код входа, который не подходит). | |
  | `:already_exists` | `already_exists`, 409 | Создаётся то, что должно быть одно: имя пользователя, тот же ключ, уже включённый код из приложения. | |
  | `:conflict` | `aborted`, 409 | Состояние изменилось между чтением и записью: версия устарела (главная, лобби, правила размещения, настройки клиента), тот же `Idempotency-Key` ещё выполняется (с `retry_after_ms`). Клиент перечитывает и решает заново. | Действие, которое состояние запрещает, — `:failed_precondition`. |
  | `:rate_limited` | `resource_exhausted`, 429 | Слишком часто: пределы частоты (`KitsulanWeb.Rpc.Limits`), медленный режим канала, пауза после неудачных входов. Всегда с `retry_after_ms` и областью. | Предел количества — `:limit_exceeded`. |
  | `:unavailable` | `unavailable`, 503 | Временный сбой: хранилище файлов отказало или недоступно, на диске кончается место. Клиент повторяет сам, с паузами (`transport.md` § 1.1), — поэтому только там, где повтор может помочь. | То, что не изменится, пока администратор не вмешается, — `:failed_precondition`. |
  | `:internal` | `internal`, 500 | Ошибка ядра: упал процесс, транзакция не прошла по неожиданной причине, исключение в команде (его ловит `KitsulanWeb.Connect`). Подробности — в журнал; человеку — `request_id`. | |

  ## Как создавать

  * `new/3` — `Error.new(:failed_precondition, "публичные файлы на сервере выключены", reason:
    :public_files_disabled)`; остальное — ключами: `reason:`, `params:`, `field_violations:`,
    `retry_after_ms:`, `rate_limit_scope:`, `details:`. Неизвестный код — `FunctionClauseError`;
    неизвестная причина или её отсутствие, где она обязательна, — `ArgumentError`: опечатка падает
    при создании, а не уходит клиенту. Тест `Kitsulan.ErrorTest` ищет неизвестные причины и в
    исходниках.
  * `invalid/3` — нарушение одного поля: `Error.invalid("display_name", "имя: не длиннее 64
    символов", reason: :too_long, params: %{max: 64, unit: :chars})`.
  * `violation/3` — нарушение для списка `field_violations:` (несколько полей, предел у поля).
  * `from_changeset/2` — ошибки `Ecto.Changeset`: нарушения по полям с причинами из меток Ecto;
    все — уникальность — `:already_exists` (тогда нужна `reason:`), иначе `:invalid_argument`.
  """

  @codes [
    :invalid_argument,
    :unauthenticated,
    :permission_denied,
    :not_found,
    :already_exists,
    :conflict,
    :rate_limited,
    :limit_exceeded,
    :failed_precondition,
    :unavailable,
    :internal
  ]

  # Под этими кодами — разные случаи: без причины клиенту их не различить.
  @reason_required [
    :failed_precondition,
    :limit_exceeded,
    :rate_limited,
    :conflict,
    :already_exists
  ]

  # Тот же порядок и смысл, что `ErrorReason` в `common.proto` (без UNSPECIFIED); сверку держит тест.
  @reasons [
    # Вход и сессия
    :session_required,
    :session_invalid,
    :wrong_credentials,
    :wrong_recovery_code,
    :wrong_code,
    :wrong_password,
    :passkey_refused,
    :login_ticket_stale,
    :challenge_expired,
    :account_deactivated,
    # Состояние
    :attachments_disabled,
    :public_files_disabled,
    :passkeys_unavailable,
    :no_passkeys,
    :owns_guilds,
    :last_admin,
    :admin_totp_required,
    :node_copy_gone,
    :release_message_locked,
    :external_links_disabled,
    :channel_follows_others,
    :thread_archived,
    :thread_locked,
    :channel_has_threads,
    :temporary_invite_requires_presence,
    # Пределы
    :message_too_long,
    :file_too_large,
    :guild_limit,
    :channel_limit,
    :role_limit,
    :reaction_limit,
    :pin_limit,
    :bookmark_limit,
    :emoji_limit,
    :sticker_limit,
    :file_quota,
    :settings_too_large,
    :short_link_limit,
    :follow_limit,
    :thread_limit,
    :thread_member_limit,
    # Частота
    :too_frequent,
    :too_many_attempts,
    :directory_applications_paused,
    :login_paused,
    :slowmode,
    :publish_rate,
    # Конфликты
    :request_in_progress,
    :version_changed,
    :report_flow_outdated,
    # Уже есть
    :username_taken,
    :passkey_exists,
    :totp_enabled,
    :already_following,
    :thread_exists,
    :report_exists,
    # Сбои
    :storage_unavailable,
    :disk_low,
    # Права
    :timed_out,
    :account_too_new,
    :membership_too_new,
    :follow_target_not_adult,
    :follow_target_needs_warning,
    :member_dms_disabled,
    :sensitive_media_blocked,
    # Свой адрес сообщества (Р364)
    :vanity_code_taken,
    :second_factor_required,
    # Журнал зашифрованного звонка (Р368)
    :voice_connection_replaced,
    :entrance_sound_limit,
    :application_limit,
    :shared_theme_limit,
    :saved_media_limit
  ]

  # `FieldReason` в `common.proto` (без UNSPECIFIED).
  @field_reasons [
    :required,
    :too_short,
    :too_long,
    :out_of_range,
    :too_many,
    :bad_format,
    :unknown_value,
    :duplicate,
    :taken,
    :not_found,
    :wrong,
    :not_allowed
  ]

  @typedoc "Что случилось — таблица «Какой код брать» в описании модуля."
  @type code ::
          :invalid_argument
          | :unauthenticated
          | :permission_denied
          | :not_found
          | :already_exists
          | :conflict
          | :rate_limited
          | :limit_exceeded
          | :failed_precondition
          | :unavailable
          | :internal

  @typedoc "Почему — значение `ErrorReason` атомом (`reasons/0`); `nil` — хватает кода."
  @type reason :: atom() | nil

  @typedoc "Что ограничено по частоте (`:rate_limited`): команда, канал (медленный режим) или клиент."
  @type rate_limit_scope :: :command | :channel | :client | nil

  @typedoc "Значения для текста причины; при создании — строки."
  @type params :: %{optional(String.t()) => String.t()}

  defmodule Violation do
    @moduledoc """
    Нарушение правила поля запроса (`common.v1.FieldViolation`): путь к полю, текст по-русски у поля
    формы, причина (`Kitsulan.Error.field_reasons/0`) и её значения. Создаёт `Kitsulan.Error.violation/3`.
    """
    @enforce_keys [:field, :description]
    defstruct [:field, :description, reason: nil, params: %{}]

    @type t :: %__MODULE__{
            field: String.t(),
            description: String.t(),
            reason: atom() | nil,
            params: Kitsulan.Error.params()
          }
  end

  @type t :: %__MODULE__{
          code: code(),
          message: String.t(),
          reason: reason(),
          params: params(),
          field_violations: [Violation.t()],
          retry_after_ms: non_neg_integer(),
          rate_limit_scope: rate_limit_scope(),
          rate_limit_scope_id: non_neg_integer(),
          request_id: String.t() | nil,
          details: [struct()]
        }

  defstruct code: :internal,
            message: "",
            reason: nil,
            params: %{},
            field_violations: [],
            retry_after_ms: 0,
            rate_limit_scope: nil,
            rate_limit_scope_id: 0,
            request_id: nil,
            # Сообщения Protobuf сверх `common.v1.Error` для `details` конверта
            # Connect и ответа мутации. Кладёт их слой RPC: контексты о контракте не знают.
            details: []

  @doc "Коды ошибок домена."
  @spec codes() :: [code()]
  def codes, do: @codes

  @doc "Причины ошибок — `ErrorReason` в `common.proto` атомами."
  @spec reasons() :: [atom()]
  def reasons, do: @reasons

  @doc "Причины нарушений полей — `FieldReason` в `common.proto` атомами."
  @spec field_reasons() :: [atom()]
  def field_reasons, do: @field_reasons

  @doc """
  Ошибка с кодом и текстом; остальное — `opts`: `reason:`, `params:`, `field_violations:` (нарушения
  или пары `{поле, описание}`), `retry_after_ms:`, `rate_limit_scope:`, `rate_limit_scope_id:`,
  `details:`. Неизвестный код — `FunctionClauseError` (и предупреждение типов при сборке, если код —
  литерал); неизвестная причина или её отсутствие там, где она обязательна (`:failed_precondition`,
  `:limit_exceeded`, `:rate_limited`, `:conflict`, `:already_exists`), — `ArgumentError`.
  """
  @spec new(code(), String.t(), keyword()) :: t()
  def new(code, message, opts \\ []) when code in @codes and is_binary(message) do
    reason = Keyword.get(opts, :reason)
    known!(reason, @reasons, "ErrorReason")

    if is_nil(reason) and code in @reason_required,
      do:
        raise(ArgumentError, "у ошибки #{inspect(code)} нужна причина (reason:) — Kitsulan.Error")

    opts =
      opts
      |> Keyword.update(:params, %{}, &stringify/1)
      |> Keyword.update(:field_violations, [], fn violations ->
        Enum.map(violations, &to_violation/1)
      end)

    struct!(%__MODULE__{code: code, message: message}, opts)
  end

  @doc """
  Нарушение одного поля: `:invalid_argument`, текст — у поля и в `message`. `opts` — `reason:` и
  `params:` нарушения (`field_reasons/0`).
  """
  @spec invalid(String.t(), String.t(), keyword()) :: t()
  def invalid(field, description, opts \\ []) do
    new(:invalid_argument, description, field_violations: [violation(field, description, opts)])
  end

  @doc "Нарушение поля для `field_violations:`; `opts` — `reason:` (`field_reasons/0`) и `params:`."
  @spec violation(String.t(), String.t(), keyword()) :: Violation.t()
  def violation(field, description, opts \\ [])
      when is_binary(field) and is_binary(description) do
    reason = Keyword.get(opts, :reason)
    known!(reason, @field_reasons, "FieldReason")

    %Violation{
      field: field,
      description: description,
      reason: reason,
      params: opts |> Keyword.get(:params, %{}) |> stringify()
    }
  end

  @doc """
  Ошибки `Ecto.Changeset` → ошибка домена. Нарушения — по полям, вложенные — через точку, элементы
  списков — номером; текст — сообщение проверки с подставленными `%{…}` (сообщения проверок пишутся
  по-русски, `message:`); причина и её значения — из меток Ecto (`validation:`, `kind:`, `count:`,
  `constraint:`). Все нарушения — уникальность — `:already_exists`, иначе `:invalid_argument`.
  `opts` — `reason:` ошибки целиком (`:username_taken`).
  """
  @spec from_changeset(Ecto.Changeset.t(), keyword()) :: t()
  def from_changeset(%Ecto.Changeset{} = changeset, opts \\ []) do
    violations =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {message, meta} ->
        text = Enum.reduce(meta, message, &interpolate/2)
        {reason, params} = changeset_reason(meta)
        {text, reason, params}
      end)
      |> flatten_fields("")
      |> Enum.map(fn {field, {text, reason, params}} ->
        violation(field, text, reason: reason, params: params)
      end)

    code =
      if violations != [] and Enum.all?(violations, &(&1.reason == :taken)),
        do: :already_exists,
        else: :invalid_argument

    message =
      case violations do
        [first | _] -> first.description
        [] -> "запрос не годится"
      end

    new(code, message, Keyword.put(opts, :field_violations, violations))
  end

  # --- Внутреннее ---

  defp known!(nil, _known, _enum), do: :ok

  defp known!(reason, known, enum) do
    unless reason in known do
      raise ArgumentError,
            "неизвестная причина ошибки #{inspect(reason)}: добавьте её в #{enum} " <>
              "(proto/kitsulan/common/v1/common.proto) и в Kitsulan.Error"
    end
  end

  defp to_violation(%Violation{} = violation), do: violation

  defp to_violation({field, description}) when is_binary(field) and is_binary(description),
    do: violation(field, description)

  defp stringify(params),
    do: Map.new(params, fn {key, value} -> {to_string(key), to_string(value)} end)

  defp interpolate({key, value}, text) when is_binary(text),
    do: String.replace(text, "%{#{key}}", value_text(value))

  defp value_text(value) when is_binary(value) or is_number(value) or is_atom(value),
    do: to_string(value)

  defp value_text(value), do: inspect(value)

  # Метки проверки Ecto → причина нарушения и её значения.
  defp changeset_reason(meta) do
    count = meta[:count]
    list? = meta[:type] == :list
    unit = if meta[:type] == :binary, do: "bytes", else: "chars"

    case {meta[:validation], meta[:kind], meta[:constraint]} do
      {:required, _, _} -> {:required, %{}}
      {:length, :min, _} when list? -> {:out_of_range, %{min: count}}
      {:length, :max, _} when list? -> {:too_many, %{max: count}}
      {:length, :min, _} -> {:too_short, %{min: count, unit: unit}}
      {:length, :max, _} -> {:too_long, %{max: count, unit: unit}}
      {:length, :is, _} -> {:bad_format, %{}}
      {:number, kind, _} -> {:out_of_range, number_bounds(kind, meta[:number])}
      {:format, _, _} -> {:bad_format, %{}}
      {:cast, _, _} -> {:bad_format, %{}}
      {:inclusion, _, _} -> {:unknown_value, %{}}
      {:exclusion, _, _} -> {:not_allowed, %{}}
      {:subset, _, _} -> {:unknown_value, %{}}
      {_, _, :unique} -> {:taken, %{}}
      {_, _, :foreign} -> {:not_found, %{}}
      {_, _, :check} -> {:not_allowed, %{}}
      _ -> {nil, %{}}
    end
  end

  defp number_bounds(kind, number) when kind in [:greater_than, :greater_than_or_equal_to],
    do: %{min: number}

  defp number_bounds(kind, number) when kind in [:less_than, :less_than_or_equal_to],
    do: %{max: number}

  defp number_bounds(_kind, _number), do: %{}

  # %{overwrite: %{allow: [...]}} → [{"overwrite.allow", ...}];
  # %{attachments: [%{}, %{blake3: [...]}]} → [{"attachments.1.blake3", ...}].
  defp flatten_fields(errors, prefix) do
    Enum.flat_map(errors, fn
      {key, %{} = nested} ->
        flatten_fields(nested, "#{prefix}#{key}.")

      {key, [%{} | _] = items} ->
        items
        |> Enum.with_index()
        |> Enum.flat_map(fn {item, index} ->
          flatten_fields(item, "#{prefix}#{key}.#{index}.")
        end)

      {key, messages} when is_list(messages) ->
        Enum.map(messages, &{"#{prefix}#{key}", &1})
    end)
  end
end
