defmodule Kitsulan.Instance.Boot do
  @moduledoc """
  Шаг запуска после `Kitsulan.Repo`: если инстанс не настроен, выдаёт код
  первоначальной настройки и пишет его в лог. Ничего не держит:
  `init/1` возвращает `:ignore`.
  """

  use GenServer

  require Logger

  alias Kitsulan.Instance
  alias Kitsulan.Instance.SetupCode

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(_opts) do
    if Instance.setup_required?() do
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

    :ignore
  end
end
