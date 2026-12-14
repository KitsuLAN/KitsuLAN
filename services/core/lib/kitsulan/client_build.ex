defmodule Kitsulan.ClientBuild do
  @moduledoc """
  Сборка веб-клиента, которую раздаёт сервер (Р279), — чтобы открытые страницы сами переходили на новую.

  Сборка клиента кладёт рядом с собой `kitsulan-build.json` (`{"build": "…"}`), край раздаёт её, а ядро
  видит тот же каталог только на чтение (`KITSULAN_CLIENT_BUILD_FILE`) или, когда общего каталога нет
  (Kubernetes, Р344), берёт файл у края по HTTP (`KITSULAN_CLIENT_BUILD_URL`). Раз в 30 секунд процесс
  сверяет номер; сменился — новую сборку выложили, и всем сессиям уходит `ClientUpdate` (обычное: клиент
  перезагрузится, когда страница не на виду). Сессия узнаёт номер и из `Synced.client_build`.

  `announce(urgent)` — по просьбе администратора (`kitsulan-admin clients-update [--now]`).
  Файла нет — номер пустой, и клиентам сравнивать не с чем. Край по HTTP не ответил — номер прежний:
  перезапуск края — не новая сборка.
  """

  use GenServer

  require Logger

  @key {__MODULE__, :build}
  @check_ms 30_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Номер сборки клиента на сервере; не знаем — пусто."
  @spec expected() :: String.t()
  def expected, do: :persistent_term.get(@key, "")

  @doc "Сказать всем сессиям о сборке сейчас; `urgent` — перезагрузиться сразу. Номера нет — отказ."
  @spec announce(boolean()) :: :ok | {:error, :unknown}
  def announce(urgent) do
    case expected() do
      "" -> {:error, :unknown}
      build -> broadcast(build, urgent)
    end
  end

  @doc "Разовая перезагрузка подключённых клиентов на всех узлах, даже без номера сборки."
  def reload_all do
    Phoenix.PubSub.broadcast(Kitsulan.PubSub, Kitsulan.Home.topic(), :clients_reload)
  end

  @doc "Сверить файл сборки сейчас (не дожидаясь проверки); сменился — разослать."
  @spec check() :: String.t()
  def check, do: GenServer.call(__MODULE__, :check)

  # --- GenServer ---

  @impl true
  def init(nil) do
    :persistent_term.put(@key, with({:ok, build} <- read(), do: build, else: (_ -> "")))
    schedule()
    {:ok, nil}
  end

  @impl true
  def handle_call(:check, _from, state) do
    refresh()
    {:reply, expected(), state}
  end

  @impl true
  def handle_info(:check, state) do
    refresh()
    schedule()
    {:noreply, state}
  end

  defp refresh do
    with {:ok, build} <- read(), true <- build != expected() do
      :persistent_term.put(@key, build)
      Logger.info("сборка веб-клиента на сервере: #{build}")

      # Файл видит каждый узел кластера ядра (Р342) — каждый говорит только своим сессиям.
      if build != "", do: broadcast(build, false, :local)
    end
  end

  # `{:ok, номер}` (пустой — сборки нет) или `:error` — источник не ответил, номер не меняется.
  defp read do
    case {Application.get_env(:kitsulan, :client_build_url),
          Application.get_env(:kitsulan, :client_build_file)} do
      {url, _} when is_binary(url) and url != "" -> fetch(url)
      {_, path} when is_binary(path) and path != "" -> read_file(path)
      _ -> {:ok, ""}
    end
  end

  defp read_file(path) do
    case File.read(path) do
      {:ok, raw} -> {:ok, build(raw)}
      {:error, _} -> {:ok, ""}
    end
  end

  defp fetch(url) do
    case Req.get(url,
           receive_timeout: 2_000,
           connect_options: [timeout: 2_000],
           retry: false,
           decode_body: false
         ) do
      {:ok, %{status: 200, body: raw}} -> {:ok, build(raw)}
      {:ok, %{status: 404}} -> {:ok, ""}
      _ -> :error
    end
  end

  defp build(raw) do
    case Jason.decode(raw) do
      {:ok, %{"build" => build}} when is_binary(build) -> String.slice(String.trim(build), 0, 100)
      _ -> ""
    end
  end

  # По просьбе администратора — всем узлам; найденная проверкой — своим сессиям (`:local`).
  defp broadcast(build, urgent, scope \\ :cluster) do
    message = {:client_update, build, urgent}

    case scope do
      :cluster -> Phoenix.PubSub.broadcast(Kitsulan.PubSub, Kitsulan.Home.topic(), message)
      :local -> Phoenix.PubSub.local_broadcast(Kitsulan.PubSub, Kitsulan.Home.topic(), message)
    end
  end

  defp schedule, do: Process.send_after(self(), :check, @check_ms)
end
