defmodule Kitsulan.Cache.Store do
  @moduledoc """
  Хранилище кеша узла (`Kitsulan.Cache`): Nebulex, локальный адаптер — ETS с двумя поколениями. Настройки
  — `config :kitsulan, Kitsulan.Cache.Store`. Когда ядро станет кластером, вторым уровнем сюда встанет
  распределённый адаптер Nebulex поверх BEAM; сброс уже идёт на все узлы.
  """
  use Nebulex.Cache, otp_app: :kitsulan, adapter: Nebulex.Adapters.Local
end
