defmodule Kitsulan.ClientBuild do
  @moduledoc """
  Сборка веб-клиента, которую раздаёт сервер (Р279), — чтобы открытые страницы сами переходили на новую.

  Сборка клиента кладёт рядом с собой `kitsulan-build.json` (`{"build": "…"}`), край раздаёт её, а ядро
  видит тот же каталог только на чтение (`KITSULAN_CLIENT_BUILD_FILE`). Раз в 30 секунд процесс сверяет
  номер; сменился — новую сборку выложили, и всем сессиям уходит `ClientUpdate` (обычное: клиент
  перезагрузится, когда страница не на виду). Сессия узнаёт номер и из `Synced.client_build`.

  `announce(urgent)` — по просьбе администратора (`kitsulan-admin clients-update [--now]`).
  Файла нет — номер пустой, и клиентам сравнивать не с чем.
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

  @doc "Сверить файл сборки сейчас (не дожидаясь проверки); сменился — разослать."
  @spec check() :: String.t()
  def check, do: GenServer.call(__MODULE__, :check)

  # --- GenServer ---

  @impl true
  def init(nil) do
    :persistent_term.put(@key, read())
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
    build = read()

    if build != expected() do
      :persistent_term.put(@key, build)
      Logger.info("сборка веб-клиента на сервере: #{build}")

      # Файл видит каждый узел кластера ядра (Р342) — каждый говорит только своим сессиям.
      if build != "", do: broadcast(build, false, :local)
    end
  end

  defp read do
    with path when is_binary(path) and path != "" <-
           Application.get_env(:kitsulan, :client_build_file),
         {:ok, raw} <- File.read(path),
         {:ok, %{"build" => build}} when is_binary(build) <- Jason.decode(raw) do
      String.slice(String.trim(build), 0, 100)
    else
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
