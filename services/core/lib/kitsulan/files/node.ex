defmodule Kitsulan.Files.Node do
  @moduledoc """
  Узел Kitsunebi целиком — для панели администратора и состояния сервера (Р299): статистика, объём
  неймспейсов, настройки узла. Паспорт ядра без неймспейса — `node:stats` или `node:settings`, на
  минуту; адрес — внутренний (`Kitsulan.Files.internal_base/0`): край эти адреса наружу не пускает.

  Отказы: `:off` — вложений на инстансе нет; `:outdated` — узел старый и маршрутов узла не знает;
  `:unavailable` — не отвечает или отказал. Ответы узла — JSON как есть, ключи строками.
  """

  alias Kitsulan.{Audit, Error, Files}

  require Logger

  @ttl 60
  @usage_batch 1000

  @type failure :: :off | :outdated | :unavailable

  @doc "Статистика узла (не старше минуты — узел сам держит её столько)."
  @spec stats() :: {:ok, map()} | {:error, failure()}
  def stats, do: request(:get, "/v1/node/stats", "node:stats")

  @doc """
  Файлы неймспейсов по именам: `%{имя => %{"files", "bytes", "node_bytes"}}`; спрашивает порциями
  по тысяче.
  """
  @spec usage([String.t()]) :: {:ok, %{String.t() => map()}} | {:error, failure()}
  def usage(names) do
    names
    |> Enum.uniq()
    |> Enum.chunk_every(@usage_batch)
    |> Enum.reduce_while({:ok, %{}}, fn batch, {:ok, acc} ->
      case request(:post, "/v1/node/usage", "node:stats", %{namespaces: batch}) do
        {:ok, found} -> {:cont, {:ok, Map.merge(acc, found)}}
        error -> {:halt, error}
      end
    end)
  end

  @doc """
  Настройки узла: `"max_bytes"` — бюджет в байтах или `nil` (90 % диска), `"budget_bytes"` — бюджет
  в действии, `"disk_total_bytes"`.
  """
  @spec settings() :: {:ok, map()} | {:error, failure()}
  def settings, do: request(:get, "/v1/node/settings", "node:settings")

  @doc """
  Поставить бюджет узла: байты или `nil` — 90 % диска. Запись «было → стало» — в журнал инстанса,
  когда узел принял.
  """
  @spec put_max_bytes(Audit.actor(), pos_integer() | nil) ::
          {:ok, map()} | {:error, failure() | Error.t()}
  def put_max_bytes(actor, bytes) when is_nil(bytes) or (is_integer(bytes) and bytes > 0) do
    with {:ok, before} <- settings(),
         {:ok, after_put} <-
           request(:put, "/v1/node/settings", "node:settings", %{max_bytes: bytes}) do
      if before["max_bytes"] != after_put["max_bytes"] do
        Audit.instance!(actor, %{
          kind: "files.node_settings",
          target_kind: "files_node",
          changes: %{"max_bytes" => [before["max_bytes"], after_put["max_bytes"]]}
        })
      end

      {:ok, after_put}
    end
  end

  def put_max_bytes(_actor, _bytes),
    do: {:error, Error.invalid("max_bytes", "число байтов больше нуля или пусто")}

  @doc "Доступность обработчика и режим автоматической генерации для публичных релизов."
  def knd1 do
    case request(:get, "/v1/node/knd1", "node:settings") do
      {:ok, %{"mode" => mode, "automatic" => enabled} = config}
      when mode in ["source", "apply-only", "unavailable"] and is_boolean(enabled) ->
        {:ok, config}

      {:ok, _} ->
        {:error, :unavailable}

      error ->
        error
    end
  end

  def put_knd1(actor, enabled) when is_boolean(enabled) do
    case request(:put, "/v1/node/knd1", "node:settings", %{automatic: enabled}) do
      {:ok, %{"mode" => "source", "automatic" => ^enabled, "previous" => previous} = config}
      when is_boolean(previous) ->
        if previous != enabled do
          Audit.instance!(actor, %{
            kind: "files.knd1",
            target_kind: "files_node",
            changes: %{"automatic_knd1" => [previous, enabled]}
          })
        end

        {:ok, config}

      {:ok, _} ->
        {:error, :unavailable}

      error ->
        error
    end
  end

  defp request(method, path, action, body \\ nil) do
    with true <- Files.url() != nil || {:error, :off},
         {:ok, base} <- Files.internal_base() do
      now = System.system_time(:second)

      passport =
        Files.sign(%{"sub" => "core", "action" => action, "iat" => now, "exp" => now + @ttl})

      options = [
        method: method,
        url: base <> path,
        headers: [{"kitsunebi-passport", passport}],
        receive_timeout: 10_000,
        connect_options: [timeout: 5_000],
        retry: false
      ]

      options = if body, do: Keyword.put(options, :json, body), else: options

      case Req.request(options) do
        {:ok, %{status: 200, body: %{} = reply}} ->
          {:ok, reply}

        {:ok, %{status: 404}} ->
          {:error, :outdated}

        {:ok, %{status: status, body: reply}} ->
          Logger.warning("kitsunebi #{path} → #{status}: #{inspect(reply)}")
          {:error, :unavailable}

        {:error, reason} ->
          Logger.warning("kitsunebi #{path}: #{inspect(reason)}")
          {:error, :unavailable}
      end
    end
  end
end
