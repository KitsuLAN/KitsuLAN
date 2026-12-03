defmodule KitsulanWeb.IssuerController do
  @moduledoc """
  `GET /.well-known/kitsulan-issuer` — подписант паспортов инстанса для Kitsunebi (Р344): строка
  `kitsulan:<hex открытого ключа>`, как в файле `KITSULAN_ISSUER_FILE`. В Compose узел читает файл из
  общего тома, в Kubernetes общего тома нет — init-контейнер узла берёт строку отсюда. Открытый ключ и
  так публичен (`InstanceInfo.public_key`).
  """

  use KitsulanWeb, :controller

  def show(conn, _params) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(200, Kitsulan.Files.issuer() <> "\n")
  end
end
