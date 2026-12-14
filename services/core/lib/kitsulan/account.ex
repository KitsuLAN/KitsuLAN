defmodule Kitsulan.Account do
  @moduledoc """
  Поток аккаунта (Р87): то, что меняет сам человек или что касается только
  его, — свой профиль, настройки, уведомления, блокировки, своё участие в
  сообществах, личные каналы.

  У потока одна голова — `account_states.version`. Каждое изменение его строк
  двигает её в той же транзакции (`change/2` или `bump!/1` внутри уже открытой),
  и строка получает эту версию.
  Блокировка строки головы упорядочивает писателей без отдельного процесса:
  следующий номер выдаётся только после фиксации предыдущего. Одна
  транзакция — один аккаунт: так писатели не заблокируют друг друга.

  После фиксации писатель сообщает сессиям человека новую версию
  (`announce/2`) — следом за своим событием, чтобы клиент сдвигал версию,
  уже применив изменение.
  """

  alias Kitsulan.Repo

  @doc "Следующая версия потока; вызывать в транзакции изменения."
  @spec bump!(non_neg_integer()) :: pos_integer()
  def bump!(user_id) do
    {1, [%{version: version}]} =
      Repo.insert_all("account_states", [%{user_id: user_id, version: 1}],
        on_conflict: [inc: [version: 1]],
        conflict_target: :user_id,
        returning: [:version]
      )

    version
  end

  @doc """
  Изменение потока: транзакция, следующая версия, `fun.(version)` пишет
  строки с этой версией и отвечает `{:ok, результат}` или `{:error, причина}`.
  Отказ откатывает и версию: номер не тратится без изменения, версии идут
  подряд — клиент по пропуску понимает, что изменение ещё в пути.
  """
  @spec change(non_neg_integer(), (pos_integer() -> {:ok, result} | {:error, reason})) ::
          {:ok, result, pos_integer()} | {:error, reason}
        when result: var, reason: var
  def change(user_id, fun) do
    Repo.transaction(fn ->
      version = bump!(user_id)

      case fun.(version) do
        {:ok, result} -> {result, version}
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> case do
      {:ok, {result, version}} -> {:ok, result, version}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Версия и порядок закреплённых личных каналов из одного снимка аккаунта."
  def head(user_id) do
    case Repo.query!("SELECT version, pinned_direct_ids FROM account_states WHERE user_id = $1", [
           user_id
         ]) do
      %{rows: [[version, ids]]} -> {version, ids}
      %{rows: []} -> {0, []}
    end
  end

  @doc "Текущая версия потока; 0 — изменений ещё не было."
  @spec version(non_neg_integer()) :: non_neg_integer()
  def version(user_id) do
    case Repo.query!("SELECT version FROM account_states WHERE user_id = $1", [user_id]) do
      %{rows: [[version]]} -> version
      %{rows: []} -> 0
    end
  end

  @doc "Сессиям человека: поток аккаунта дошёл до `version` (после события изменения)."
  @spec announce(non_neg_integer(), pos_integer()) :: :ok
  def announce(user_id, version),
    do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{user_id}", {:account_version, version})
end
