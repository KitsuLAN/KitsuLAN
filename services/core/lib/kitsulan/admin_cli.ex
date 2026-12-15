defmodule Kitsulan.AdminCLI do
  @moduledoc """
  Админ-CLI сервера (Ш9а, Р154): `docker compose exec core kitsulan-admin <команда>`. Скрипт
  `kitsulan-admin` зовёт `main_encoded/1` через `bin/kitsulan rpc` в работающем ядре — сетевого API
  для администратора нет. Команды — те же функции, что у Connect (`Kitsulan.Admin`), в журнал
  инстанса — с пометкой «CLI».

  Ядро здесь не останавливается никогда: ошибка — строкой, а не `System.halt`.
  """

  alias Kitsulan.{Admin, Audit, Error}

  @help """
  kitsulan-admin — администрирование сервера KitsuLAN

    setup-code                     выдать код первичной настройки на 10 минут
    users [начало имени]           люди сервера
    user <имя>                     один человек
    deactivate <имя> [причина]     отключить учётную запись: вход закрыт, данные на месте (Р125)
    reactivate <имя> [причина]     включить снова
    sessions-close <имя>           закрыть все сессии — войти можно снова
    reset-access <имя>             сбросить доступ: код восстановления на сутки, сессии закрыты (Р12)
    admin grant|revoke <имя>       выдать или снять администратора сервера
    settings [имя значение]        настройки администрирования
    audit [N]                      последние N записей журнала инстанса (20)
    status                         состояние сервера
    support-bundle                 отчёт для поддержки (JSON) без секретов и личных данных
    clients-update [--now]         открытым страницам — перейти на сборку клиента на сервере;
                                   --now — сразу, иначе когда страница не на виду (Р279)
    backup                         как сделать бэкап сервера
  """

  @doc "Вход скрипта: аргументы — base64 строк, разделённых нулевым байтом."
  @spec main_encoded(String.t()) :: :ok
  def main_encoded(encoded) do
    args =
      case Base.decode64(encoded) do
        {:ok, ""} -> []
        {:ok, raw} -> raw |> String.trim_trailing(<<0>>) |> String.split(<<0>>)
        :error -> ["help"]
      end

    main(args)
  end

  @doc "Выполнить команду и напечатать итог."
  @spec main([String.t()]) :: :ok
  def main(args) do
    case run(args) do
      {:ok, text} -> IO.puts(text)
      {:error, %Error{message: message}} -> IO.puts("ошибка: " <> message)
      {:error, message} when is_binary(message) -> IO.puts("ошибка: " <> message)
    end
  end

  defp run([]), do: {:ok, @help}
  defp run(["help" | _]), do: {:ok, @help}

  defp run(["setup-code"]) do
    if Kitsulan.Instance.setup_required?() do
      {:ok, Kitsulan.Instance.SetupCode.issue()}
    else
      {:error, "инстанс уже настроен"}
    end
  end

  defp run(["users" | query]) do
    users = Admin.list_users(Enum.join(query, " "), 500, 0)
    {:ok, Enum.map_join(users, "\n", &line/1) <> "\nвсего: #{length(users)}"}
  end

  defp run(["user", name]), do: with_user(name, &{:ok, details(Admin.view(&1))})

  defp run(["deactivate", name | reason]) do
    with_user(name, fn user ->
      with {:ok, view} <- Admin.deactivate(:cli, user.id, Enum.join(reason, " ")),
           do: {:ok, "отключён: " <> line(view)}
    end)
  end

  defp run(["reactivate", name | reason]) do
    with_user(name, fn user ->
      with {:ok, view} <- Admin.reactivate(:cli, user.id, Enum.join(reason, " ")),
           do: {:ok, "включён: " <> line(view)}
    end)
  end

  defp run(["sessions-close", name]) do
    with_user(name, fn user ->
      with {:ok, count} <- Admin.close_sessions(:cli, user.id),
           do: {:ok, "закрыто сессий: #{count}"}
    end)
  end

  defp run(["reset-access", name]) do
    with_user(name, fn user ->
      with {:ok, code} <- Admin.reset_access(:cli, user.id) do
        {:ok,
         """
         Код восстановления для #{user.username}: #{code}
         Действует сутки и один раз. Передайте его человеку: «Забыли пароль?» → имя и этот код →
         новый пароль. Все его сессии закрыты.\
         """}
      end
    end)
  end

  defp run(["admin", action, name]) when action in ["grant", "revoke"] do
    with_user(name, fn user ->
      with {:ok, view} <- Admin.set_admin(:cli, user.id, action == "grant"),
           do: {:ok, line(view)}
    end)
  end

  defp run(["settings"]) do
    {:ok, Admin.settings() |> Enum.sort() |> Enum.map_join("\n", fn {k, v} -> "#{k} = #{v}" end)}
  end

  defp run(["settings", name, value]) do
    with {:ok, value} <- Admin.set_setting(:cli, name, value), do: {:ok, "#{name} = #{value}"}
  end

  defp run(["audit"]), do: run(["audit", "20"])

  defp run(["audit", count]) do
    case Integer.parse(count) do
      {n, ""} when n > 0 ->
        entries = Audit.instance_entries(min(n, 1000))
        {:ok, Enum.map_join(Enum.reverse(entries), "\n", &audit_line/1)}

      _ ->
        {:error, "audit N — число записей"}
    end
  end

  defp run(["status"]), do: {:ok, Jason.encode!(Admin.status(), pretty: true)}
  defp run(["support-bundle"]), do: {:ok, Jason.encode!(Admin.support_bundle(), pretty: true)}

  defp run(["clients-update" | flags]) when flags in [[], ["--now"]] do
    urgent = flags == ["--now"]
    build = Kitsulan.ClientBuild.check()

    case Kitsulan.ClientBuild.announce(urgent) do
      :ok ->
        Audit.instance!(:cli, %{
          kind: "clients.update",
          target_kind: "client_build",
          changes: %{"build" => [nil, build], "urgent" => [nil, urgent]}
        })

        {:ok, "клиентам ушло: сборка #{build}#{if urgent, do: ", сразу", else: ""}"}

      {:error, :unknown} ->
        {:error,
         "сборка клиента на сервере не известна: нет kitsulan-build.json (KITSULAN_CLIENT_DIR)"}
    end
  end

  # Бэкап — служба `backup` на restic (Ш6ж, П1): у ядра нет доступа к томам других служб.
  defp run(["backup"]) do
    {:ok,
     """
     Бэкап сервера делает служба `backup` (restic, deploy/README.md, «Бэкап»):
       RESTIC_REPOSITORY=… docker compose -f deploy/compose.yaml --profile backup up -d
       docker compose -f deploy/compose.yaml --profile backup run --rm backup backup.sh   # сейчас
     Пароль репозитория служба пишет в журнал один раз — сохраните его вне сервера.\
     """}
  end

  defp run(_unknown), do: {:error, "неизвестная команда; kitsulan-admin help — список"}

  defp with_user(name, fun) do
    case Admin.find_user(name) do
      nil -> {:error, "нет человека «#{name}»"}
      user -> fun.(user)
    end
  end

  defp line(view) do
    flags =
      [
        if(view.admin, do: "администратор"),
        if(view.deactivated_at, do: "отключён"),
        if(view.totp, do: "код из приложения")
      ]
      |> Enum.reject(&is_nil/1)

    name =
      if view.user.display_name in [nil, ""],
        do: view.user.username,
        else: "#{view.user.username} (#{view.user.display_name})"

    ["#{view.user.id}", name | flags]
    |> Kernel.++(["устройств: #{view.devices}", "вход: #{date(view.last_seen_at)}"])
    |> Enum.join("  ")
  end

  defp details(view) do
    """
    #{line(view)}
    создан: #{date(view.created_at)}
    отключён: #{date(view.deactivated_at)}\
    """
  end

  defp audit_line(entry) do
    who =
      case entry.source do
        :cli -> "CLI"
        :server -> "сервер"
        :rpc -> "человек #{entry.actor_id}"
        :panel -> "панель, человек #{entry.actor_id}"
      end

    target =
      if entry.target_id == 0,
        do: entry.target_kind,
        else: "#{entry.target_kind} #{entry.target_id}"

    changes = if entry.changes == %{}, do: "", else: " " <> Jason.encode!(entry.changes)
    reason = if entry.reason == "", do: "", else: " — " <> entry.reason
    "#{date(entry.inserted_at)}  #{who}  #{entry.kind}  #{target}#{changes}#{reason}"
  end

  defp date(nil), do: "—"
  defp date(%DateTime{} = at), do: at |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end
