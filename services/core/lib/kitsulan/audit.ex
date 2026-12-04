defmodule Kitsulan.Audit do
  @moduledoc """
  Журнал аудита (Р149): одна таблица с областью — инстанс или сообщество. Кто (человек или сам
  сервер), откуда (команда или CLI на сервере), что сделано и с чем, причина, «было → стало», когда.
  Запись — в транзакции действия: без очередей, которые могли бы выбросить запись. Без адресов и
  личных данных. Срок — настройка инстанса (`audit_log_days`), уборка — `Kitsulan.Janitor`.
  """

  import Ecto.Query

  alias Kitsulan.{Repo, Snowflake}

  @scopes %{instance: 1, guild: 2}
  @sources %{rpc: 1, cli: 2, server: 3, panel: 4}

  @typedoc """
  Кто действует: человек командой (Connect), администратор в панели администратора (Р298),
  администратор CLI на сервере или сам сервер по сроку (уборка, например надгробие удалённой
  учётной записи, Р287).
  """
  @type actor :: {:rpc, non_neg_integer()} | {:panel, non_neg_integer()} | :cli | :server

  @typedoc """
  Запись: вид, цель и её имя на момент действия (журнал сообщества, Р363 — читается и после удаления цели),
  причина, «было → стало» (`%{"поле" => [было, стало]}`, nil — не было или больше нет), подробности.
  """
  @type entry :: %{
          optional(:target_kind) => String.t(),
          optional(:target_id) => non_neg_integer(),
          optional(:target_name) => String.t(),
          optional(:reason) => String.t(),
          optional(:changes) => map(),
          optional(:options) => map(),
          required(:kind) => String.t()
        }

  @doc "Записать действие над инстансом — в той же транзакции, что и действие."
  @spec instance!(Ecto.Repo.t() | module(), actor(), entry()) :: :ok
  def instance!(repo \\ Repo, actor, entry), do: record!(repo, :instance, 0, actor, entry)

  @doc "Записать действие в сообществе."
  @spec guild!(Ecto.Repo.t() | module(), non_neg_integer(), actor(), entry()) :: :ok
  def guild!(repo \\ Repo, guild_id, actor, entry),
    do: record!(repo, :guild, guild_id, actor, entry)

  defp record!(repo, scope, scope_id, actor, entry) do
    {actor_id, source} =
      case actor do
        {:rpc, user_id} -> {user_id, :rpc}
        {:panel, user_id} -> {user_id, :panel}
        :cli -> {nil, :cli}
        :server -> {nil, :server}
      end

    repo.insert_all("audit_log", [
      %{
        id: Snowflake.next_id(),
        scope: @scopes[scope],
        scope_id: scope_id,
        actor_id: actor_id,
        source: @sources[source],
        kind: entry.kind,
        target_kind: Map.get(entry, :target_kind, ""),
        target_id: Map.get(entry, :target_id, 0),
        reason: entry |> Map.get(:reason, "") |> String.slice(0, 512),
        changes: Map.get(entry, :changes, %{}),
        target_name: entry |> Map.get(:target_name, "") |> String.slice(0, 200),
        options: Map.get(entry, :options, %{}),
        inserted_at: DateTime.utc_now()
      }
    ])

    :ok
  end

  @typedoc "Чей журнал: инстанса или сообщества."
  @type scope :: :instance | {:guild, non_neg_integer()}

  @doc """
  Записи журнала — новые первыми. Страницами: `before_id` — id последней записи прошлой страницы;
  `kind` — только этот вид или `kinds` — эти; `actor_id` — только его действия; `limit` — сколько (50).
  """
  @spec entries(scope(), keyword()) :: [map()]
  def entries(scope, opts \\ []) do
    {code, scope_id} = scope_key(scope)

    query =
      from a in "audit_log",
        where: a.scope == ^code and a.scope_id == ^scope_id,
        order_by: [desc: a.id],
        limit: ^Keyword.get(opts, :limit, 50),
        select: %{
          id: a.id,
          actor_id: a.actor_id,
          source: a.source,
          kind: a.kind,
          target_kind: a.target_kind,
          target_id: a.target_id,
          reason: a.reason,
          changes: a.changes,
          target_name: a.target_name,
          options: a.options,
          inserted_at: type(a.inserted_at, :utc_datetime_usec)
        }

    query =
      case Keyword.get(opts, :kind) do
        nil -> query
        kind -> where(query, [a], a.kind == ^kind)
      end

    query =
      case Keyword.get(opts, :kinds) do
        nil -> query
        kinds -> where(query, [a], a.kind in ^kinds)
      end

    query =
      case Keyword.get(opts, :actor_id) do
        nil -> query
        actor_id -> where(query, [a], a.actor_id == ^actor_id)
      end

    query =
      case Keyword.get(opts, :before_id) do
        nil -> query
        before_id -> where(query, [a], a.id < ^before_id)
      end

    query |> Repo.all() |> Enum.map(&%{&1 | source: source_name(&1.source)})
  end

  @doc "Последние записи инстанса — новые первыми."
  @spec instance_entries(pos_integer()) :: [map()]
  def instance_entries(limit), do: entries(:instance, limit: limit)

  @doc "Какие виды записей есть в журнале — для отбора."
  @spec kinds(scope()) :: [String.t()]
  def kinds(scope) do
    {code, scope_id} = scope_key(scope)

    Repo.all(
      from a in "audit_log",
        where: a.scope == ^code and a.scope_id == ^scope_id,
        distinct: true,
        order_by: a.kind,
        select: a.kind
    )
  end

  defp scope_key(:instance), do: {@scopes.instance, 0}
  defp scope_key({:guild, guild_id}), do: {@scopes.guild, guild_id}

  defp source_name(code) do
    {name, ^code} = Enum.find(@sources, fn {_name, value} -> value == code end)
    name
  end

  @doc """
  Убрать записи старше срока из настроек инстанса (Р149) — функцией базы `sweep_audit_log` (Р314):
  удалять из журнала рабочая роль ядра не может, а записи моложе суток функция не трогает. Сколько убрано.
  """
  @spec sweep() :: non_neg_integer()
  def sweep do
    %{rows: [[count]]} = Repo.query!("SELECT sweep_audit_log()")
    count
  end
end
