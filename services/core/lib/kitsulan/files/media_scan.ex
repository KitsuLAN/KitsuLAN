defmodule Kitsulan.Files.MediaScan do
  @moduledoc "Проверка одного файла через локальный сокет. Служба не получает адреса и ключи."
  alias Kitsulan.Files

  @limit 16 * 1024 * 1024

  def check(%{"size" => size, "ns" => ns, "blake3" => hex, "mime" => mime}, deadline)
      when size in 1..@limit do
    with path when is_binary(path) and path != "" <- Application.get_env(:kitsulan, :media_socket),
         {:ok, base} <- Files.internal_base(),
         {:ok, token} <- Files.scan_passport(ns, hex),
         {:ok, socket} <-
           :gen_tcp.connect({:local, path}, 0, [:binary, active: false, send_timeout: 1000], 300) do
      try do
        type = if String.starts_with?(mime, "video/"), do: 2, else: 1

        with :ok <- :gen_tcp.send(socket, <<type, size::32>>),
             {:ok, %{status: 200, body: ^size}} <-
               download(socket, base, ns, hex, token, size, deadline),
             {:ok, reply} <- :gen_tcp.recv(socket, 0, remaining(deadline)) do
          case reply do
            "clear" -> {:ok, :clear}
            "sensitive" -> {:ok, :sensitive}
            _ -> :error
          end
        else
          _ -> :error
        end
      after
        :gen_tcp.close(socket)
      end
    else
      _ -> :error
    end
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  def check(_, _), do: :error

  defp remaining(deadline), do: max(1, deadline - System.monotonic_time(:millisecond))

  defp download(socket, base, ns, hex, token, size, deadline) do
    Req.get("#{base}/v1/ns/#{ns}/blob/#{hex}",
      headers: [{"authorization", "Bearer " <> token}],
      receive_timeout: remaining(deadline),
      finch: [pool_timeout: 500],
      compressed: false,
      decode_body: false,
      redirect: false,
      retry: false,
      into: fn {:data, chunk}, {req, resp} ->
        count = if is_integer(resp.body), do: resp.body, else: 0
        total = count + byte_size(chunk)

        if resp.status == 200 and total <= size and remaining(deadline) > 1 and
             :gen_tcp.send(socket, chunk) == :ok,
           do: {:cont, {req, %{resp | body: total}}},
           else: {:halt, {req, %{resp | body: :failed}}}
      end
    )
  end
end
