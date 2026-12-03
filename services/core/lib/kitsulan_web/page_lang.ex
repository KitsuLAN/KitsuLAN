# SPDX-License-Identifier: AGPL-3.0-or-later
defmodule KitsulanWeb.PageLang do
  @moduledoc """
  Язык страниц ядра для браузера — страницы ключа доступа (`KitsulanWeb.PasskeyController`) и страницы
  ошибки (`KitsulanWeb.ErrorHTML`): первый из русского и английского в `Accept-Language`, иначе
  английский.
  """

  @spec from_conn(Plug.Conn.t()) :: :ru | :en
  def from_conn(conn) do
    conn
    |> Plug.Conn.get_req_header("accept-language")
    |> List.first("")
    |> String.split(",")
    |> Enum.find_value(:en, fn tag ->
      case tag |> String.split(";") |> hd() |> String.trim() |> String.downcase() do
        "ru" <> _ -> :ru
        "en" <> _ -> :en
        _ -> nil
      end
    end)
  end
end
