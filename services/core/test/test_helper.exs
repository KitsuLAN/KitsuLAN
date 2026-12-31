ExUnit.start(exclude: [:bench])
Ecto.Adapters.SQL.Sandbox.mode(Kitsulan.Repo, :manual)

# Автопроверка через 10 секунд делала загрузки зависимыми от диска разработчика.
# Ручную проверку из панели оставляем настоящей. Отказ при low проверяет AttachmentFlowTest.
defmodule Kitsulan.TestDisk do
  @behaviour Kitsulan.Health.Check
  alias Kitsulan.Health.Disk

  defdelegate name(), to: Disk
  defdelegate run(), to: Disk
  defdelegate warning(report), to: Disk
  defdelegate every_ms(), to: Disk
  def first_ms, do: nil

  def initial do
    gib = 1024 * 1024 * 1024
    Map.merge(Disk.initial(), %{status: "ok", free_bytes: 20 * gib, total_bytes: 100 * gib})
  end
end

:ok = Supervisor.terminate_child(Kitsulan.Health, Kitsulan.Health.Disk)
{:ok, _} = Supervisor.start_child(Kitsulan.Health, {Kitsulan.Health.Runner, Kitsulan.TestDisk})
