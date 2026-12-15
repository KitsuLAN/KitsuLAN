defmodule Kitsulan.Instance.Boot do
  @moduledoc "Первичная настройка после запуска Repo. В строгом режиме код выдаёт только CLI."

  use GenServer

  require Logger

  alias Kitsulan.Instance
  alias Kitsulan.Instance.SetupCode

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(_opts) do
    if Instance.setup_required?() do
      if Application.fetch_env!(:kitsulan, :privacy) == "strict" do
        Logger.warning("Инстанс не настроен. Получите код командой kitsulan-admin setup-code")
      else
        code = SetupCode.issue()

        Logger.warning("""

        ================================================================
          Инстанс KitsuLAN не настроен.
          Код первоначальной настройки: #{code}

          Введите его в клиенте при подключении к инстансу. Пока инстанс
          не настроен, код меняется при каждом перезапуске ядра.
        ================================================================
        """)
      end
    end

    :ignore
  end
end
