defmodule KitsulanWeb.Admin.Cookie do
  @moduledoc """
  Cookie панели администратора (Р298): подписана и зашифрована, только для своего сайта, без
  доступа из JS. Отдельным модулем без зависимостей: её берут и конвейер `:admin`
  (`KitsulanWeb.Router`), и сокет LiveView (`KitsulanWeb.Endpoint`) — при компиляции, а точка
  входа и маршрутизатор зависят друг от друга.
  """

  @options [
    store: :cookie,
    key: "_kitsulan_admin",
    signing_salt: "kA7uQm2c",
    encryption_salt: "Zp4vR8xe",
    same_site: "Strict",
    http_only: true
  ]

  @doc "Настройки `Plug.Session`."
  def options, do: @options
end
