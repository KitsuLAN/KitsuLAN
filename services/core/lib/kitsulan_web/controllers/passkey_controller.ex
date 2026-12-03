defmodule KitsulanWeb.PasskeyController do
  @moduledoc """
  `GET /passkey` — страница ключа доступа для приложения Tauri (мост WebAuthn, Р315, Р331).

  В окне приложения ключа нет: его страница — `tauri://localhost`, а ключ привязан к имени сервера.
  Приложение открывает эту страницу в системном браузере; вызов ядра, порт и метка — после `#`, на
  сервер они не уходят. Скрипт страницы (`priv/static/passkey/passkey.js`) спрашивает ключ и отдаёт
  ответ только на `http://127.0.0.1:<порт>` — приложению на этом же компьютере.

  `GET /passkey?relay=<код>` — ответ ключа через ядро (Р334): ключ спрашивает браузер любого
  устройства. Варианты и кто просит — в страницу сразу (`Kitsulan.Identity.PasskeyRelays.view/2`, как
  `GetPasskeyRelay`); ответ ключа скрипт отдаёт командой `CompletePasskeyRelay`, приложение заберёт его
  опросом. Ядро здесь лишь раздаёт страницу и пересылает ответ: проверит его обычная команда, с
  которой придёт приложение.
  """

  use KitsulanWeb, :controller

  alias Kitsulan.Error
  alias Kitsulan.Identity.{PasskeyRelays, Passkeys}
  alias Kitsulan.Instance
  alias KitsulanWeb.Rpc.{Limits, Proto}

  plug :put_view, html: KitsulanWeb.PasskeyHTML
  plug :put_layout, false

  # Алгоритмы ключа, которые проверяет ядро (`wax_`): ES256, EdDSA, RS256 — как у клиента.
  @key_algorithms [-7, -8, -257]

  def show(conn, params) do
    lang = lang(conn)

    conn
    |> put_resp_header("cache-control", "no-store")
    |> render(:show,
      lang: lang,
      t: KitsulanWeb.PasskeyHTML.texts(lang),
      instance: Instance.settings().name,
      available: Passkeys.available?(),
      relay: relay(params["relay"], conn, lang)
    )
  end

  # Просьба ответа ключа через ядро: варианты и кто просит — для скрипта; не нашлась — что сказать.
  defp relay(nil, _conn, _lang), do: nil

  defp relay(code, conn, lang) when is_binary(code) do
    ip = conn.remote_ip |> :inet.ntoa() |> to_string()

    with :ok <- Limits.check(:passkey_relay_code, ip),
         {:ok, row, same_address} <- PasskeyRelays.view(code, ip) do
      %{
        code: code,
        kind: row.kind,
        options: options_json(Proto.passkey_relay_options(row.kind, row.options)),
        device: row.device_name,
        client: client_label(row.client_kind, row.client_version, lang),
        address: row.remote_ip,
        sameAddress: same_address,
        expires: Proto.to_ms(row.expires_at)
      }
    else
      {:error, %Error{code: :rate_limited}} -> :limited
      _ -> :gone
    end
  end

  defp relay(_code, _conn, _lang), do: :gone

  # Варианты в JSON `@simplewebauthn/browser` — как у клиента (`PasskeyRoutes`): байты — base64url.
  defp options_json({:request, options}) do
    %{
      challenge: b64(options.challenge),
      rpId: options.rp_id,
      timeout: options.timeout_ms,
      userVerification: "required",
      allowCredentials:
        Enum.map(options.allow_credential_ids, &%{id: b64(&1), type: "public-key"})
    }
  end

  defp options_json({:creation, options}) do
    %{
      challenge: b64(options.challenge),
      rp: %{id: options.rp_id, name: options.rp_name},
      user: %{
        id: b64(options.user_handle),
        name: options.user_name,
        displayName: options.user_display_name
      },
      pubKeyCredParams: Enum.map(@key_algorithms, &%{type: "public-key", alg: &1}),
      timeout: options.timeout_ms,
      attestation: "none",
      authenticatorSelection: %{
        residentKey: "required",
        requireResidentKey: true,
        userVerification: "required"
      },
      excludeCredentials:
        Enum.map(options.exclude_credential_ids, &%{id: b64(&1), type: "public-key"})
    }
  end

  defp b64(bytes), do: Base.url_encode64(bytes, padding: false)

  defp client_label(kind, version, lang) do
    name =
      case {kind, lang} do
        {:desktop, :ru} -> "приложение для компьютера"
        {:desktop, :en} -> "desktop app"
        {:web, :ru} -> "веб-клиент"
        {:web, :en} -> "web client"
        {:mobile, :ru} -> "мобильное приложение"
        {:mobile, :en} -> "mobile app"
        {_other, :ru} -> "клиент"
        {_other, :en} -> "client"
      end

    String.trim("#{name} #{version}")
  end

  # Язык страницы — первый из русского и английского в `Accept-Language`; иначе английский.
  defp lang(conn) do
    conn
    |> get_req_header("accept-language")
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
