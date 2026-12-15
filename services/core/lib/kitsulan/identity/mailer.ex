defmodule Kitsulan.Identity.Mailer do
  @moduledoc "Р401. Ключ и реквизиты SMTP из отдельного секрета. В письмах нет имени, IP и ссылок."
  require Logger

  def load! do
    case System.get_env("KITSULAN_EMAIL_FILE", "") do
      "" -> :ok
      path -> :persistent_term.put(__MODULE__, parse!(File.read!(path)))
    end
  end

  def parse!(json) do
    %{"key" => encoded, "host" => host, "from" => from} = m = Jason.decode!(json)
    <<key::binary-size(32)>> = Base.decode64!(encoded)
    true = valid?(from)
    true = is_binary(host) and host != ""
    port = Map.get(m, "port", 587)
    true = port in 1..65535

    auth =
      case {m["username"], m["password"]} do
        {nil, nil} ->
          [auth: :never]

        {u, p} when is_binary(u) and is_binary(p) and u != "" and p != "" ->
          [auth: :always, username: u, password: p]
      end

    %{key: key, host: String.to_charlist(host), port: port, from: from, auth: auth}
  rescue
    _ -> raise ArgumentError, "Проверьте секрет KITSULAN_EMAIL_FILE"
  end

  def config, do: :persistent_term.get(__MODULE__, nil)
  def enabled?, do: config() != nil

  # Поддерживаем только обычные адреса ASCII. Без отображаемого имени и заголовков.
  def valid?(address) do
    byte_size(address) <= 254 and not String.contains?(address, "..") and
      Regex.match?(
        ~r/\A(?!\.)(?![^@]{65})[a-zA-Z0-9._%+-]+(?<!\.)@(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,63}\z/,
        address
      )
  end

  def send_code(address, purpose, code) do
    case config() do
      %{test: pid} ->
        send(pid, {:email, address, purpose, code})

      config ->
        action =
          %{
            "link" => "Confirm email",
            "reset" => "Reset password",
            "ip" => "Confirm sign-in from a new IP"
          }[purpose]

        tls = [
          verify: :verify_peer,
          cacerts: :public_key.cacerts_get(),
          server_name_indication: config.host,
          versions: [:"tlsv1.3", :"tlsv1.2"],
          customize_hostname_check: [
            match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
          ]
        ]

        opts =
          [
            relay: config.host,
            port: config.port,
            hostname: String.split(config.from, "@") |> List.last() |> String.to_charlist(),
            no_mx_lookups: true,
            retries: 0,
            timeout: 5000,
            tls: :always,
            tls_options: tls
          ] ++ config.auth

        body =
          "From: #{config.from}\r\nTo: #{address}\r\nSubject: KitsuLAN - #{action}\r\nContent-Type: text/plain; charset=us-ascii\r\n\r\n#{action}: #{code}\r\nValid for 10 minutes. Never share this code.\r\nIf you did not request it, ignore this email.\r\n"

        case :gen_smtp_client.send_blocking({config.from, [address], body}, opts) do
          receipt when is_binary(receipt) -> :ok
          _ -> Logger.warning("Почта KitsuLAN: SMTP не принял письмо")
        end
    end
  end
end
