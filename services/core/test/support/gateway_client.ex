defmodule KitsulanWeb.GatewayClient do
  @moduledoc """
  Настоящий WebSocket-клиент шлюза для тестов (`Mint.WebSocket`): бинарные
  кадры `ClientFrame` туда, `ServerFrame` обратно, как у живого клиента.

      client = GatewayClient.connect(port)
      {client, %{kind: {:hello, _}}} = GatewayClient.recv(client)
  """

  alias Kitsulan.Gateway.V1, as: GW

  defstruct [:conn, :ref, :websocket, pending: []]

  @doc "Поднимает тестовый HTTP-сервер с Endpoint ядра; возвращает порт."
  def start_server do
    {:ok, server} =
      Bandit.start_link(
        plug: KitsulanWeb.Endpoint,
        scheme: :http,
        ip: :loopback,
        port: 0,
        startup_log: false
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    {server, port}
  end

  def connect(port, path \\ "/gateway") do
    {:ok, conn} = Mint.HTTP.connect(:http, "localhost", port, protocols: [:http1])
    {:ok, conn, ref} = Mint.WebSocket.upgrade(:ws, conn, path, [])
    {conn, status, headers, rest, foreign} = await_upgrade(conn, ref, nil, [], [])

    # Как в `recv/2`: чужое — обратно в ящик. Сокет Mint (`active: :once`)
    # взводится снова, только когда его сообщение разобрано: выброшенное
    # сообщение другого клиента оглушает тот клиент до конца теста.
    for message <- Enum.reverse(foreign), do: send(self(), message)

    {:ok, conn, websocket} = Mint.WebSocket.new(conn, ref, status, headers)
    client = %__MODULE__{conn: conn, ref: ref, websocket: websocket}
    feed(client, rest)
  end

  def send_frame(%__MODULE__{} = client, %GW.ClientFrame{} = frame) do
    send_raw(client, {:binary, GW.ClientFrame.encode(frame)})
  end

  def send_raw(%__MODULE__{} = client, raw) do
    {:ok, websocket, data} = Mint.WebSocket.encode(client.websocket, raw)
    {:ok, conn} = Mint.WebSocket.stream_request_body(client.conn, client.ref, data)
    %{client | conn: conn, websocket: websocket}
  end

  @doc """
  Следующий кадр сервера: `%ServerFrame{}`, `{:closed, code}` или
  `:timeout`.
  """
  def recv(client, timeout \\ 2_000) do
    {client, result, foreign} = receive_frame(client, timeout, [])

    # Сообщения сокетов других клиентов того же теста — обратно в ящик.
    for message <- Enum.reverse(foreign), do: send(self(), message)
    {client, result}
  end

  defp receive_frame(%__MODULE__{pending: [next | rest]} = client, _timeout, foreign),
    do: {%{client | pending: rest}, next, foreign}

  defp receive_frame(client, timeout, foreign) do
    receive do
      message ->
        case Mint.WebSocket.stream(client.conn, message) do
          {:ok, conn, responses} ->
            data = for {:data, _ref, data} <- responses, do: data
            receive_frame(feed(%{client | conn: conn}, data), timeout, foreign)

          {:error, conn, _reason, _responses} ->
            {%{client | conn: conn}, {:closed, :error}, foreign}

          :unknown ->
            receive_frame(client, timeout, [message | foreign])
        end
    after
      timeout -> {client, :timeout, foreign}
    end
  end

  @doc "Пропускает кадры, пока не придёт подходящий; `:timeout`, если не дождались."
  def recv_until(client, predicate, timeout \\ 2_000) do
    case recv(client, timeout) do
      {client, :timeout} ->
        {client, :timeout}

      {client, frame} ->
        if predicate.(frame), do: {client, frame}, else: recv_until(client, predicate, timeout)
    end
  end

  def close(%__MODULE__{} = client) do
    Mint.HTTP.close(client.conn)
    :ok
  end

  defp feed(client, chunks) do
    Enum.reduce(chunks, client, fn data, client ->
      {:ok, websocket, frames} = Mint.WebSocket.decode(client.websocket, data)

      decoded =
        Enum.flat_map(frames, fn
          {:text, json} -> [Jason.decode!(json)]
          {:binary, bin} -> [GW.ServerFrame.decode(bin)]
          {:close, code, _reason} -> [{:closed, code}]
          _ -> []
        end)

      %{client | websocket: websocket, pending: client.pending ++ decoded}
    end)
  end

  defp await_upgrade(conn, ref, status, headers, foreign) do
    receive do
      message ->
        case Mint.WebSocket.stream(conn, message) do
          # Не наш сокет (другой клиент теста, служебные сообщения
          # Plug.Test) — отложить и вернуть в ящик после подъёма.
          :unknown ->
            await_upgrade(conn, ref, status, headers, [message | foreign])

          {:ok, conn, responses} ->
            upgrade_responses(conn, ref, status, headers, foreign, responses)
        end
    after
      5_000 -> raise "WebSocket не поднялся"
    end
  end

  defp upgrade_responses(conn, ref, status, headers, foreign, responses) do
    {status, headers, done, rest} =
      Enum.reduce(responses, {status, headers, false, []}, fn
        {:status, ^ref, s}, {_, h, d, r} -> {s, h, d, r}
        {:headers, ^ref, h}, {s, _, d, r} -> {s, h, d, r}
        {:done, ^ref}, {s, h, _, r} -> {s, h, true, r}
        {:data, ^ref, data}, {s, h, d, r} -> {s, h, d, r ++ [data]}
        _, acc -> acc
      end)

    if done or status == 101,
      do: {conn, status, headers, rest, foreign},
      else: await_upgrade(conn, ref, status, headers, foreign)
  end
end
