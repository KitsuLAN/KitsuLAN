defmodule KitsulanWeb.WebhookMultipart do
  @moduledoc "Р410. Читаем файлы по частям во временные файлы Plug, ограничивая каждый файл и JSON отдельно."
  import Plug.Conn

  def read(conn) do
    parts(conn, Kitsulan.Instance.limits(), nil, %{})
  rescue
    Plug.UploadError -> :invalid
    ArgumentError -> :invalid
    Plug.Parsers.ParseError -> :invalid
  end

  defp parts(conn, limits, payload, files) do
    case read_part_headers(conn, length: 8192, read_length: 8192) do
      {:done, c} when map_size(files) > 0 ->
        {:ok, payload || "{}", Map.to_list(files) |> Enum.sort(), c}

      {:ok, headers, c} ->
        with {_, disposition} <- List.keyfind(headers, "content-disposition", 0),
             ["form-data", params] <- :binary.split(disposition, ";") do
          part(c, limits, payload, files, Plug.Conn.Utils.params(params))
        else
          _ -> :invalid
        end

      _ ->
        :invalid
    end
  end

  defp part(c, limits, nil, files, %{"name" => "payload_json"}) do
    case read_part_body(c, length: 32_768, read_length: 32_768) do
      {:ok, body, c} when byte_size(body) <= 32_768 -> parts(c, limits, body, files)
      _ -> :large
    end
  end

  defp part(c, limits, payload, files, %{"name" => key, "filename" => name}) do
    with [_, id] <- Regex.run(~r/\Afiles\[([0-9])\]\z/, key),
         index = String.to_integer(id),
         true <- index < limits.max_attachments_per_message and not Map.has_key?(files, index),
         true <- byte_size(name) in 1..255 and String.valid?(name),
         false <- Regex.match?(~r/[\p{Cc}\\\/]/u, name),
         path = Plug.Upload.random_file!("webhook"),
         {:ok, result} <-
           File.open(
             path,
             [:write, :binary, :raw],
             &stream(c, &1, limits.max_attachment_bytes, 0)
           ) do
      case result do
        {:ok, conn, n} when n > 0 ->
          parts(conn, limits, payload, Map.put(files, index, %{name: name, path: path, size: n}))

        :large ->
          :large

        _ ->
          :invalid
      end
    else
      _ -> :invalid
    end
  end

  defp part(_, _, _, _, _), do: :invalid

  defp stream(conn, io, max, total) do
    case read_part_body(conn, length: 262_144, read_length: 262_144) do
      {status, chunk, c} when status in [:ok, :more] ->
        size = total + byte_size(chunk)

        cond do
          size > max -> :large
          :file.write(io, chunk) != :ok -> :invalid
          status == :more -> stream(c, io, max, size)
          true -> {:ok, c, size}
        end

      _ ->
        :invalid
    end
  end
end
