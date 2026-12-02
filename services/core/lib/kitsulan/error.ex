defmodule Kitsulan.Error do
  @moduledoc """
  Ошибка домена ядра: контексты возвращают `{:error, %Kitsulan.Error{}}` и о транспорте не знают.
  К контракту (`common.v1.Error`) её приводит `KitsulanWeb.Connect.error_proto/1`: в конверт ошибки
  Connect для вызова по HTTP и в `MutationResult.error` для мутации по шлюзу. Таблица «код → Connect →
  HTTP» — `KitsulanWeb.Connect` (`@codes`) и `docs/contracts/transport.md` § 1.

  ## Поля

  * `code` — что случилось, одним словом; по нему клиент решает, что делать дальше (таблица ниже).
  * `message` — текст по-русски. Клиент показывает его человеку, когда своего текста для случая не
    знает (мост Fluxer — `RestBridge.toHttpError`), поэтому пишется для человека: что не так и, если
    можно, что сделать («сначала передайте или удалите свои сообщества»). Технические подробности —
    в журнал (`Logger`), не сюда.
  * `field_violations` — `[{поле, описание}]`: какое поле запроса не годится и почему. Поле — имя из
    `.proto` в snake_case, вложенное — через точку (`"overwrite.allow"`, `"attachments.blake3"`);
    клиент ставит описание у этого поля формы. Подтверждение действия (пароль, код, ключ) — тоже
    нарушение у своего поля: `"password"`, `"code"`, `"passkey"`.
  * `retry_after_ms`, `rate_limit_scope`, `rate_limit_scope_id` — только у `:rate_limited` (и у
    `:conflict` для ещё выполняющегося `Idempotency-Key`): когда повторить и что именно ограничено —
    команда, канал (медленный режим, id канала) или весь клиент.
  * `details` — сообщения Protobuf сверх `common.v1.Error`, когда причину нужно разобрать по частям
    (`identity.v1.AccountDeletionBlocked` — какие сообщества мешают удалению). Кладёт их слой RPC:
    контексты о контракте не знают. Едут только в конверте Connect; в ответ мутации шлюза не попадают.

  ## Какой код брать

  | Код | Connect, HTTP | Когда | Не путать |
  |---|---|---|---|
  | `:invalid_argument` | `invalid_argument`, 400 | Запрос не разобрался или нарушает правила полей: длина, формат, пустое, число больше 2^63−1. Почти всегда с `field_violations` — `invalid/2`. | Верный запрос, которому мешает состояние, — `:failed_precondition`. |
  | `:limit_exceeded` | `failed_precondition`, 400 | Предел инстанса: длина сообщения, число гильдий у человека, реакций у сообщения, закрепов в канале, размер файла. | Частота — `:rate_limited`. |
  | `:failed_precondition` | `failed_precondition`, 400 | Действие невозможно в нынешнем состоянии, и повтор того же запроса не поможет: возможность выключена на инстансе (вложения, публичные файлы, ключи по IP), не выполнено условие (нет ни одного ключа, человек владеет сообществами, он последний администратор), вызов ключа при регистрации или подтверждении истёк либо потрачен, копии файла уже нет. Клиент сам не повторяет. | Изменение между чтением и записью — `:conflict`; временный сбой — `:unavailable`; нет прав у человека — `:permission_denied`. |
  | `:unauthenticated` | `unauthenticated`, 401 | Нет действующей сессии или токен не подошёл. Команда входа без сессии не может впустить по присланному: неверные пароль, код второго шага, код восстановления, ключ; негодный, истёкший или потраченный билет второго шага и вызов ключа. | **Никогда при живой сессии**: клиент считает 401 погасшей сессией. Неверное подтверждение действия (пароль, код, ключ) у вошедшего — `:permission_denied` с нарушением у поля. |
  | `:permission_denied` | `permission_denied`, 403 | Сессия есть, а права нет: роль в сообществе, только администратору инстанса, чужой ресурс, который человек видит. Не подошло подтверждение действия — с нарушением у поля (`"password"`, `"code"`, `"passkey"`). | Ресурс, о существовании которого человек знать не должен, — `:not_found`; выключенная возможность инстанса — `:failed_precondition`. |
  | `:not_found` | `not_found`, 404 | Сущности нет или она человеку не видна: ответ одинаковый, чтобы не выдать её существование (чужой канал, код входа, который не подходит). | |
  | `:already_exists` | `already_exists`, 409 | Создаётся то, что должно быть одно: имя пользователя, тот же ключ, уже включённый код из приложения. | |
  | `:conflict` | `aborted`, 409 | Состояние изменилось между чтением и записью: версия устарела (главная, лобби, правила размещения), тот же `Idempotency-Key` ещё выполняется (с `retry_after_ms`). Клиент перечитывает и решает заново. | Действие, которое состояние запрещает, — `:failed_precondition`. |
  | `:rate_limited` | `resource_exhausted`, 429 | Слишком часто: пределы частоты (`KitsulanWeb.Rpc.Limits`), медленный режим канала, пауза после неудачных входов. Всегда с `retry_after_ms` и областью. | Предел количества — `:limit_exceeded`. |
  | `:unavailable` | `unavailable`, 503 | Временный сбой: хранилище файлов отказало или недоступно, на диске кончается место. Клиент повторяет сам, с паузами (`transport.md` § 1.1), — поэтому только там, где повтор может помочь. | То, что не изменится, пока администратор не вмешается, — `:failed_precondition`. |
  | `:internal` | `internal`, 500 | Ошибка ядра: упал процесс, транзакция не прошла по неожиданной причине. Подробности — в журнал. | |

  ## Как создавать

  * `new/3` — `Error.new(:failed_precondition, "публичные файлы на сервере выключены")`; поля сверх
    кода и текста — ключами: `field_violations:`, `retry_after_ms:`, `rate_limit_scope:`, `details:`.
  * `invalid/2` — нарушение одного поля: `Error.invalid("username", "не короче 2 символов")`.
  """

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

  @typedoc "Что ограничено по частоте (`:rate_limited`): команда, канал (медленный режим) или клиент."
  @type rate_limit_scope :: :command | :channel | :client | nil

  @type t :: %__MODULE__{
          code: code(),
          message: String.t(),
          field_violations: [{field :: String.t(), description :: String.t()}],
          retry_after_ms: non_neg_integer(),
          rate_limit_scope: rate_limit_scope(),
          rate_limit_scope_id: non_neg_integer(),
          details: [struct()]
        }

  defstruct code: :internal,
            message: "",
            field_violations: [],
            retry_after_ms: 0,
            rate_limit_scope: nil,
            rate_limit_scope_id: 0,
            # Сообщения Protobuf сверх `common.v1.Error` для `details` конверта
            # Connect. Кладёт их слой RPC: контексты о контракте не знают.
            details: []

  @doc "Ошибка с кодом и текстом; остальные поля — `opts` (`field_violations:`, `details:` и т. п.)."
  @spec new(code(), String.t(), keyword()) :: t()
  def new(code, message, opts \\ []), do: struct!(%__MODULE__{code: code, message: message}, opts)

  @doc "Нарушение правила одного поля запроса: `:invalid_argument`, текст — у поля и в `message`."
  @spec invalid(String.t(), String.t()) :: t()
  def invalid(field, description) do
    new(:invalid_argument, description, field_violations: [{field, description}])
  end
end
