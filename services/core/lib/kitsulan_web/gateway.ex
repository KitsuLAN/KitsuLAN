defmodule KitsulanWeb.Gateway do
  @moduledoc """
  Шлюз в кластере ядра (Р342): сессии и соединения — в группах `:pg` своей области, видных всем
  узлам. `{:session, id}` — сессия для `Resume` с любого узла, `{:connections, человек}` — предел
  соединений на человека по всему кластеру (Р150). Своя область, а не области состава кластера:
  вступления сессий не будят `Kitsulan.Cluster`.
  """

  @groups :kitsulan_gateway

  @doc "Область `:pg` шлюза."
  def groups, do: @groups

  @doc "Процесс области в дереве приложения."
  def pg_child_spec, do: %{id: @groups, start: {:pg, :start_link, [@groups]}}
end
