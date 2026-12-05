defmodule KitsulanWeb.RpcHelpers do
  @moduledoc """
  Вызов команд в тестах так, как их шлёт клиент Connect: `POST
  /rpc/<сервис>/<метод>`, тело Protobuf. `call/5` возвращает
  `{:ok, ответ}` или `{:error, код_connect, common.v1.Error | nil, conn}`.

      use KitsulanWeb.ConnCase, async: false
      import KitsulanWeb.RpcHelpers
      setup :put_client_ip
  """

  @doc "Свой адрес клиента на тест: пределы частоты по адресу не пересекаются."
  def put_client_ip(%{conn: conn}) do
    {:ok,
     conn: %{conn | remote_ip: {10, :rand.uniform(254), :rand.uniform(254), :rand.uniform(254)}}}
  end

  @doc """
  Сообщество без системного канала (Р364): вступление проходит молча, без «участник вошёл», — тесты считают
  сообщения каналов. `token` — у кого `manage_guild`.
  """
  def quiet_joins(conn, guild_id, token) do
    request = %Kitsulan.Guild.V1.UpdateGuildRequest{guild_id: guild_id, system_channel_id: 0}
    {:ok, _} = call(conn, "kitsulan.guild.v1.GuildService", "UpdateGuild", request, token: token)
    :ok
  end

  @doc "Вызов команды; `opts` — `token:` и `headers:`."
  def call(conn, service, method, request, opts \\ []) do
    request_module = request.__struct__

    headers =
      [{"content-type", "application/proto"}] ++
        Keyword.get(opts, :headers, []) ++
        case Keyword.get(opts, :token) do
          nil -> []
          token -> [{"authorization", "Bearer " <> token}]
        end

    conn =
      headers
      |> Enum.reduce(conn, fn {k, v}, c -> Plug.Conn.put_req_header(c, k, v) end)
      |> Phoenix.ConnTest.dispatch(
        KitsulanWeb.Endpoint,
        :post,
        "/rpc/#{service}/#{method}",
        request_module.encode(request)
      )

    decode(conn, response_module(request_module))
  end

  defp response_module(request_module) do
    request_module
    |> Module.split()
    |> List.update_at(-1, &String.replace_suffix(&1, "Request", "Response"))
    |> Module.concat()
  end

  defp decode(%Plug.Conn{status: 200} = conn, response_module) do
    {:ok, response_module.decode(conn.resp_body)}
  end

  defp decode(conn, _response_module) do
    body = JSON.decode!(conn.resp_body)

    detail = detail(body, Kitsulan.Common.V1.Error)
    {:error, body["code"], detail, conn}
  end

  @doc "Сообщение `module` из `details` ошибки Connect (ответ — `conn` из `call/5`)."
  def error_detail(%Plug.Conn{} = conn, module), do: detail(JSON.decode!(conn.resp_body), module)

  defp detail(body, module) do
    type = module.full_name()

    Enum.find_value(body["details"] || [], fn
      %{"type" => ^type, "value" => value} -> module.decode(Base.decode64!(value, padding: false))
      _ -> nil
    end)
  end
end
