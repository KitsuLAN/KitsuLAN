defmodule KitsulanWeb.LiveKitWebhook do
  @moduledoc """
  Вебхук LiveKit (Ш7): `POST /livekit/webhook`. Подпись — JWT ключа узла с хешем сырого тела
  (`Kitsulan.Voice.LiveKit.verify_webhook/2`), поэтому тело читается здесь, до любых парсеров. Узлы
  друзей (Р341) шлют его снаружи, через край. Неверная подпись или чужой ключ — 401; верное событие —
  процессу места, ответ сразу.
  """

  @behaviour Plug

  import Plug.Conn

  alias Kitsulan.Voice
  alias Kitsulan.Voice.LiveKit

  @max_body 1_000_000

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    with true <- Voice.enabled?(),
         {:ok, body, conn} <- read_body(conn, length: @max_body),
         {:ok, node, event} <-
           LiveKit.verify_webhook(body, conn |> get_req_header("authorization") |> List.first()) do
      Voice.webhook(node, event)
      send_resp(conn, 200, "")
    else
      _ -> send_resp(conn, 401, "")
    end
  end
end
