# Поддельный узел Kitsunebi для страниц панели (Р299): проверяет паспорт узла — без неймспейса, с
# нужным действием, подписан ключом инстанса — и отвечает статистикой.
defmodule KitsulanWeb.Admin.FakeNode do
  @moduledoc false
  use Plug.Router

  alias Kitsulan.Instance.Key

  plug :match
  plug :dispatch

  get "/v1/node/stats" do
    reply(conn, "node:stats", fn state ->
      state.max_bytes
      |> stats(state.used, Map.get(state, :damaged, 0))
      |> s3(Map.get(state, :s3))
    end)
  end

  post "/v1/node/usage" do
    {:ok, body, conn} = read_body(conn)
    %{"namespaces" => names} = Jason.decode!(body)

    reply(conn, "node:stats", fn _ ->
      Map.new(names, &{&1, %{files: 3, bytes: 1_048_576, node_bytes: 524_288}})
    end)
  end

  get "/v1/node/knd1" do
    if Agent.get(:fake_node, &(&1.mode == :legacy)) do
      send_resp(conn, 404, "")
    else
      reply(conn, "node:settings", fn state ->
        %{mode: Map.get(state, :worker, "source"), automatic: Map.get(state, :automatic, false)}
        |> Map.merge(Map.get(state, :extra, %{}))
      end)
    end
  end

  put "/v1/node/knd1" do
    {:ok, body, conn} = read_body(conn)
    %{"automatic" => value} = Jason.decode!(body)

    reply(conn, "node:settings", fn state ->
      true = is_boolean(value)
      Agent.update(:fake_node, &Map.put(&1, :automatic, value))
      %{mode: "source", automatic: value, previous: Map.get(state, :automatic, false)}
    end)
  end

  get "/v1/node/knd1/releases" do
    case Agent.get(:fake_node, &Map.get(&1, :jobs)) do
      nil ->
        send_resp(conn, 404, "")

      jobs ->
        after_id = fetch_query_params(conn).query_params["after"] |> String.to_integer()

        reply(conn, "node:settings", fn _ ->
          %{releases: Enum.filter(jobs, &(&1.id > after_id)) |> Enum.take(100)}
        end)
    end
  end

  post "/v1/node/knd1/releases/:id/:action" do
    {:ok, "", conn} = read_body(conn)
    id = String.to_integer(id)
    [token] = get_req_header(conn, "kitsunebi-passport")
    %{"action" => "node:settings"} = verify!(token)

    status =
      Agent.get_and_update(:fake_node, fn state ->
        {Map.get(state, :conflict, false), %{state | calls: [{id, action} | state.calls]}}
      end)

    conn = put_resp_content_type(conn, "application/json")

    if status do
      send_resp(conn, 409, Jason.encode!(%{error: "stale_release"}))
    else
      send_resp(
        conn,
        if(action == "cancel", do: 200, else: 202),
        Jason.encode!(%{id: id, action: action})
      )
    end
  end

  get "/v1/node/settings" do
    reply(conn, "node:settings", &settings/1)
  end

  put "/v1/node/settings" do
    {:ok, body, conn} = read_body(conn)
    %{"max_bytes" => max} = Jason.decode!(body)
    Agent.update(:fake_node, &%{&1 | max_bytes: max})
    reply(conn, "node:settings", &settings/1)
  end

  # Указатель релиза (Р307): узел принимает его без паспорта — проверяет подпись сам.
  put "/v1/public/releases" do
    {:ok, token, conn} = read_body(conn)
    Agent.update(:fake_node, &%{&1 | calls: [{:pointer, token} | &1.calls]})
    conn |> put_resp_content_type("application/json") |> send_resp(200, ~s({"seq":2}))
  end

  defp reply(conn, action, build) do
    state = Agent.get(:fake_node, & &1)

    if state.mode == :outdated do
      send_resp(conn, 404, "")
    else
      [token] = get_req_header(conn, "kitsunebi-passport")
      claims = verify!(token)
      true = claims["action"] == action and is_nil(claims["namespace"])
      true = claims["iss"] == Kitsulan.Files.issuer()
      Agent.update(:fake_node, &%{&1 | calls: [action | &1.calls]})

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(build.(state)))
    end
  end

  defp settings(state),
    do: %{
      max_bytes: state.max_bytes,
      budget_bytes: state.max_bytes || 9_000,
      disk_total_bytes: 10_000
    }

  # Узел с шардами в S3 (Р345) и удержанием для бэкапа (Р346).
  defp s3(stats, nil), do: stats

  defp s3(stats, keep_since) do
    stats
    |> put_in([:space, :backend], "s3")
    |> put_in([:space, :cache_bytes], 5 * 1_048_576)
    |> put_in([:space, :backup_kept_bytes], 3 * 1_048_576)
    |> put_in([:maintenance, :backup_keep_since], keep_since)
  end

  defp stats(max_bytes, used, damaged) do
    %{
      computed_at: 1_796_100_000,
      version: %{
        version: "0.1.0",
        commit: "abc123def456",
        commit_time: "2026-12-01T08:00:00Z",
        dirty: false,
        built_at: "2026-12-01T08:10:00Z"
      },
      space: %{
        used_bytes: used,
        budget_bytes: max_bytes || 9_000,
        max_bytes: max_bytes,
        disk_total_bytes: 1_000_000_000_000,
        disk_free_bytes: 500_000_000_000,
        shards: 4,
        shard_bytes: used + 2048,
        garbage_bytes: 2048
      },
      files: %{
        files: 12,
        contents: 10,
        bytes: 7_000,
        images: %{files: 5, bytes: 3_000},
        videos: %{files: 1, bytes: 2_000}
      },
      large: %{
        pinned: %{files: 1, bytes: 1_000},
        held: %{files: 2, bytes: 2_000},
        past_term: %{files: 0, bytes: 0},
        released: %{files: 3, bytes: 3_000}
      },
      swarm: %{
        swarms: 2,
        people: 3,
        seeders: 2,
        probes_ok: 4,
        probes_failed: 1,
        peer: "available",
        recalls: 0
      },
      maintenance: %{
        last: %{at: 1_796_099_000, collected: 2, released: 1, compacted: 0},
        next_at: 1_796_102_600,
        backup_hold: false
      },
      config: %{
        public_url: "https://chat.example/files",
        cors_origins: ["https://chat.example"],
        trusted_proxies: ["edge"],
        trusted_issuers: 1,
        peer: true,
        peer_address: "chat.example:6881"
      },
      integrity: %{
        round_started_at: 1_796_000_000,
        round_done_at: 1_795_900_000,
        checked_bytes: 4096,
        damaged_chunks: damaged,
        damaged_files: damaged
      },
      uploads: 0,
      previews: 7
    }
  end

  defp verify!(token) do
    [h, p, s] = String.split(token, ".")

    true =
      :crypto.verify(:eddsa, :none, h <> "." <> p, Base.url_decode64!(s, padding: false), [
        Key.public_key(),
        :ed25519
      ])

    Jason.decode!(Base.url_decode64!(p, padding: false))
  end
end

defmodule KitsulanWeb.Admin.FilesTest do
  @moduledoc """
  Р299: «Файлы» панели администратора — узел Kitsunebi по паспорту узла, проверка «Хранилище
  файлов», очередь ядра, квоты больших файлов, правила размещения; файлы в карточке сообщества.
  """
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Phoenix.LiveViewTest

  alias Kitsulan.{Audit, Health, Repo}
  alias Kitsulan.Files.{Holds, Node}

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Сессия панели — токеном владельца в её cookie: вход формой проверяет `PanelTest`, а предел
  # частоты входа считает попытки и по имени.
  setup %{conn: conn, owner: token} do
    %{conn: Plug.Test.init_test_session(conn, %{"admin_token" => token}), rpc: conn}
  end

  defp fake_node(mode \\ :ok, used \\ 1_000) do
    {:ok, _} =
      Agent.start_link(fn -> %{mode: mode, max_bytes: nil, used: used, calls: []} end,
        name: :fake_node
      )

    {:ok, server} =
      Bandit.start_link(plug: KitsulanWeb.Admin.FakeNode, port: 0, startup_log: false)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")
    on_exit(fn -> Application.put_env(:kitsulan, :files_url, previous) end)
  end

  # Большое вложение (Р311): строка вложения со сроком — у своего сообщения в своём канале.
  defp held!(user_id, guild_id, hash, size, opts \\ []) do
    Kitsulan.DataCase.as_owner(fn ->
      until = DateTime.add(DateTime.utc_now(), Keyword.get(opts, :in_s, 86_400))
      [channel_id, message_id] = for _ <- 1..2, do: System.unique_integer([:positive])

      Repo.query!("INSERT INTO channels (id, kind, inserted_at) VALUES ($1, 1, now())", [
        channel_id
      ])

      Repo.query!(
        "INSERT INTO messages (channel_id, id, author_id, content, created_pts, inserted_at) VALUES ($1, $2, $3, '', 1, now())",
        [channel_id, message_id, user_id]
      )

      Repo.insert_all("message_attachments", [
        %{
          channel_id: channel_id,
          message_id: message_id,
          position: 0,
          author_id: user_id,
          guild_id: guild_id,
          namespace: "kitsulan:guild:#{guild_id}",
          blake3: :binary.copy(<<hash>>, 32),
          name: "file",
          size: size,
          held_until: until,
          pinned: Keyword.get(opts, :pinned, false)
        }
      ])
    end)
  end

  test "без вложений: узла нет; очередь ядра, квоты и правила размещения — словами", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/admin/files")
    html = render_async(view)
    assert html =~ "Вложений на сервере нет"
    assert view |> element("#quotas") |> render() =~ "8,0 ГиБ"
    assert view |> element("#quotas") |> render() =~ "32,0 ГиБ"

    rules = view |> element("#rules") |> render()
    assert rules =~ "По умолчанию"
    assert rules =~ "остальные файлы"
    assert rules =~ "держать 7 дн., рой здоров от 2 чел."
    assert rules =~ "отправитель — администратор сервера"
    assert rules =~ "держать всегда, рой здоров от 2 чел., вне квоты"

    assert %{status: "off"} = Health.check_now(:files)
  end

  test "узел: версия, место, файлы, рой, обслуживание — по паспорту узла", %{conn: conn} do
    fake_node()
    {:ok, view, _html} = live(conn, ~p"/admin/files")
    render_async(view)

    assert view |> element("#node") |> render() =~ "abc123def456"
    space = view |> element("#space") |> render()
    assert space =~ "8,8 КиБ — 90 % диска, по умолчанию"
    assert space =~ "4 · 3,0 КиБ"
    assert has_element?(view, "#space-meter")
    assert view |> element("#node-files") |> render() =~ "5 · 2,9 КиБ"
    assert view |> element("#large") |> render() =~ "3 · 2,9 КиБ"
    swarm = view |> element("#swarm") |> render()
    assert swarm =~ "отвечает"
    assert swarm =~ "прошли 4, не прошли 1"

    assert view |> element("#maintenance") |> render() =~
             "убрано файлов 2, отпущено копий 1, сжато шардов 0"

    integrity = view |> element("#integrity") |> render()
    assert integrity =~ "4,0 КиБ"
    refute integrity =~ "кусков"

    config = view |> element("#node-config") |> render()
    assert config =~ "https://chat.example/files"
    assert config =~ "chat.example:6881 — адрес для раздающих"
    assert config =~ "edge"

    assert "node:stats" in Agent.get(:fake_node, & &1.calls)
    assert space =~ "диск узла"
    refute space =~ "Держит для бэкапа"
  end

  test "узел на S3: кеш и удалённое, которое держится для снимков бэкапа (Р345, Р346)", %{
    conn: conn
  } do
    fake_node()
    Agent.update(:fake_node, &Map.put(&1, :s3, 1_796_000_000))
    {:ok, view, _html} = live(conn, ~p"/admin/files")
    render_async(view)

    space = view |> element("#space") |> render()
    assert space =~ "S3, кеш прочитанного на диске — 5,0 МиБ"
    assert space =~ "3,0 МиБ удалённого — снимки с 30.11.2026 00:53 UTC"
  end

  test "проверка «Хранилище файлов»: в порядке, мало места, узел не отвечает, старый узел" do
    fake_node(:ok, 7_000)

    assert %{status: "ok", used_bytes: 7_000, node_commit: "abc123def456"} =
             Health.check_now(:files)

    Agent.update(:fake_node, &%{&1 | used: 8_500})
    assert %{status: "low"} = Health.check_now(:files)
    assert :files in Health.problems()

    # Порча на диске узла — беда, даже когда места хватает.
    Agent.update(:fake_node, &Map.merge(&1, %{used: 1_000, damaged: 2}))

    assert %{status: "failed", problem: "на диске узла испорчены файлы: 2"} =
             Health.check_now(:files)

    Agent.update(:fake_node, &%{&1 | mode: :outdated})
    assert %{status: "unknown", outdated: true} = Health.check_now(:files)
    refute :files in Health.problems()
  end

  test "после исчерпания квоты новый файл отклоняется, повтор уже занятого разрешён", ctx do
    size = 1024 * 1024
    {:ok, ^size} = Kitsulan.Admin.set_setting(:cli, "large_quota_user_bytes", to_string(size))
    held!(ctx.user_id, ctx.guild_id, 1, size)
    ns = "kitsulan:guild:#{ctx.guild_id}"

    check = fn hash ->
      Holds.check(%{id: ctx.user_id}, ctx.guild_id, [{ns, :binary.copy(<<hash>>, 32), size}])
    end

    assert :ok = check.(1)
    assert {:error, %{reason: :file_quota}} = check.(2)
  end

  test "квоты: больше всех заняли — файл один раз, закреплённые и после срока не в счёт",
       %{conn: conn} = ctx do
    held!(ctx.user_id, ctx.guild_id, 1, 3_000_000)
    held!(ctx.user_id, ctx.guild_id, 1, 3_000_000)
    held!(ctx.user_id, ctx.guild_id, 2, 1_000_000, pinned: true)
    held!(ctx.owner_id, ctx.guild_id, 3, 2_000_000)
    held!(ctx.owner_id, ctx.guild_id, 4, 9_000_000, in_s: -60)

    # Файлы релизов (Р307) — в квоте сообщества, не человека; файл двух версий — один раз.
    Repo.insert_all("release_files", [
      %{
        guild_id: ctx.guild_id,
        name: "r",
        seq: 1,
        blake3: :binary.copy(<<5>>, 32),
        size: 1_000_000
      },
      %{
        guild_id: ctx.guild_id,
        name: "r",
        seq: 2,
        blake3: :binary.copy(<<5>>, 32),
        size: 1_000_000
      }
    ])

    assert Holds.top(:user, 10) == [{ctx.user_id, 3_000_000}, {ctx.owner_id, 2_000_000}]
    assert Holds.top(:guild, 10) == [{ctx.guild_id, 6_000_000}]

    {:ok, view, _html} = live(conn, ~p"/admin/files")
    people = view |> element("#top-people") |> render()
    assert people =~ ~r/@fox.*2,9 МиБ.*@owner.*1,9 МиБ/s
    assert view |> element("#top-guilds") |> render() =~ "5,7 МиБ"
  end

  test "бюджет узла — в журнал инстанса «было → стало»; ничего не поменялось — без записи", ctx do
    fake_node()
    assert {:ok, %{"max_bytes" => 5_000}} = Node.put_max_bytes({:panel, ctx.owner_id}, 5_000)
    assert {:ok, %{"max_bytes" => 5_000}} = Node.put_max_bytes({:panel, ctx.owner_id}, 5_000)
    assert {:ok, %{"max_bytes" => nil}} = Node.put_max_bytes({:panel, ctx.owner_id}, nil)

    assert [
             %{changes: %{"max_bytes" => [5_000, nil]}},
             %{changes: %{"max_bytes" => [nil, 5_000]}}
           ] =
             Audit.entries(:instance, kind: "files.node_settings")

    assert {:error, %Kitsulan.Error{field_violations: [%{field: "max_bytes"}]}} =
             Node.put_max_bytes(:cli, 0)
  end

  test "карточка сообщества — его файлы на узле и по каналам; обзор — проверка хранилища",
       %{conn: conn} = ctx do
    fake_node()
    sent = say(ctx.rpc, ctx.owner, ctx.public, "два файла")

    Kitsulan.DataCase.as_owner(fn ->
      Repo.insert_all(
        "message_attachments",
        for {size, position} <- Enum.with_index([1_048_576, 2_097_152]) do
          %{
            channel_id: ctx.public,
            message_id: sent.message.message_id,
            position: position,
            author_id: ctx.owner_id,
            guild_id: ctx.guild_id,
            namespace: "kitsulan:guild:#{ctx.guild_id}",
            blake3: :binary.copy(<<position>>, 32),
            name: "file",
            size: size
          }
        end
      )
    end)

    assert Kitsulan.Admin.channel_files([ctx.public, ctx.secret]) == %{
             ctx.public => %{files: 2, bytes: 3_145_728}
           }

    {:ok, view, _html} = live(conn, ~p"/admin/guilds/#{ctx.guild_id}")
    render_async(view)
    assert view |> element("#guild-files") |> render() =~ "3 · 1,0 МиБ, на узле 512,0 КиБ"
    assert view |> element("#channel-#{ctx.public}") |> render() =~ "2 · 3,0 МиБ"
    refute view |> element("#channel-#{ctx.secret}") |> render() =~ "МиБ"

    {:ok, view, _html} = live(conn, ~p"/admin")
    assert has_element?(view, "#health-files")
  end

  test "трекер сообщества (Р357): по умолчанию выключен, включается в настройках файлов", %{
    conn: conn
  } do
    {:ok, view, html} = live(conn, ~p"/admin/files")
    assert html =~ "Трекер сообщества"
    refute Kitsulan.Instance.settings().torrent_tracker

    assert view |> form("#files-form", %{"torrent_tracker" => "true"}) |> render_submit() =~
             "Сохранено."

    assert Kitsulan.Instance.settings().torrent_tracker

    assert [%{changes: %{"torrent_tracker" => _}}] =
             for(
               entry <- Audit.entries(:instance, kind: "instance.settings"),
               Map.has_key?(entry.changes, "torrent_tracker"),
               do: entry
             )
  end

  test "настройки файлов: тронутые поля — в настройки инстанса и в журнал «панель»", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/admin/files")

    html =
      view
      |> form("#files-form", %{
        "max_attachment_bytes" => "8192",
        "large_attachment_bytes" => "100",
        "large_quota_user_bytes" => "8",
        "large_quota_guild_bytes" => "0,5",
        "link_previews" => "false"
      })
      |> render_submit()

    assert html =~ "Сохранено."
    settings = Kitsulan.Instance.settings()
    assert settings.max_attachment_bytes == 8 * 1024 * 1024 * 1024
    assert settings.large_attachment_bytes == 100 * 1024 * 1024
    assert settings.large_quota_guild_bytes == 512 * 1024 * 1024
    refute settings.link_previews
    assert Kitsulan.Instance.limits().large_attachment_bytes == 100 * 1024 * 1024
    assert Holds.quotas().guild == 512 * 1024 * 1024

    kinds =
      for entry <- Audit.entries(:instance, kind: "instance.settings"),
          entry.source == :panel,
          field <- Map.keys(entry.changes),
          do: field

    assert Enum.sort(kinds) ==
             ~w(large_attachment_bytes large_quota_guild_bytes link_previews max_attachment_bytes)

    # Большое вложение больше предела — отказ; оба вниз — по порядку.
    html =
      view
      |> form("#files-form", %{"large_attachment_bytes" => "9000"})
      |> render_submit()

    assert html =~ "не больше предела вложения"

    view
    |> form("#files-form", %{"max_attachment_bytes" => "10", "large_attachment_bytes" => "5"})
    |> render_submit()

    assert %{max_attachment_bytes: 10_485_760, large_attachment_bytes: 5_242_880} =
             Kitsulan.Instance.settings()

    assert view |> form("#files-form", %{"max_attachment_bytes" => "ноль"}) |> render_submit() =~
             "нужно число больше нуля"
  end

  defp job(id, state) do
    %{
      id: id,
      issuer: "kitsulan:abc",
      namespace: "mods:7",
      name: "Pilot",
      seq: 2,
      from: String.duplicate("a", 64),
      to: String.duplicate("b", 64),
      state: state,
      remaining: 0,
      completed: 1,
      failed: 0
    }
  end

  test "KND1: статистика, ручные действия и журнал", %{conn: conn} do
    fake_node()

    extra = %{
      cache_limit: 1024,
      bases: 3,
      evict: true,
      bytes_per_ms: 128,
      running: true,
      queued: 3,
      statistics: %{
        patches: 1,
        cache_bytes: 256,
        potential_bytes: 4096,
        usage: %{downloads: 7, saved_payload_bytes: 768, generation_ms: 321},
        results: %{generated: %{count: 1, elapsed_ms: 158}}
      }
    }

    jobs = [
      job(1, "available"),
      job(2, "pending"),
      job(3, "failed"),
      %{job(4, "done") | completed: 0},
      job(5, "cancelled")
    ]

    Agent.update(:fake_node, &Map.merge(&1, %{jobs: jobs, extra: extra}))
    {:ok, view, _} = live(conn, ~p"/admin/files")
    assert render_async(view, 1_000) =~ "158 мс"
    assert has_element?(view, "#knd1-stats", "256 Б")
    assert has_element?(view, "#knd1-usage", "768 Б")
    assert has_element?(view, "#knd1-usage", "321 мс")
    assert has_element?(view, "#knd1-policy", "128")
    assert has_element?(view, "#knd1-jobs", "все сравнения")
    assert has_element?(view, "#knd1-job-3", "Не удалось составить план")
    assert has_element?(view, "#knd1-job-4", "Готовые патчи используются повторно")
    assert has_element?(view, "#knd1-job-3 [phx-value-action=generate]")
    refute has_element?(view, "#knd1-job-2 [phx-value-action=generate]")
    refute has_element?(view, "#knd1-job-4 [phx-value-action=retry]")
    assert has_element?(view, "#knd1-job-5 [phx-value-action=generate]")

    for {id, action} <- [{1, "generate"}, {2, "cancel"}, {3, "retry"}] do
      view |> element("#knd1-job-#{id} [phx-value-action=#{action}]") |> render_click()
      assert render_async(view, 1_000) =~ "Узел принял команду"

      assert [%{source: :panel, target_id: ^id}] =
               Audit.entries(:instance, kind: "files.knd1_#{action}")
    end

    refute Agent.get(:fake_node, &Map.has_key?(&1, :automatic))
  end

  test "KND1: прежняя статистика без политики и счётчиков выдачи", %{conn: conn} do
    fake_node()
    extra = %{cache_limit: 1024, statistics: %{patches: 1, cache_bytes: 256, potential_bytes: 512}}
    Agent.update(:fake_node, &Map.put(&1, :extra, extra))
    {:ok, view, _} = live(conn, ~p"/admin/files")
    render_async(view, 1_000)
    assert has_element?(view, "#knd1-stats", "256 Б")
    refute has_element?(view, "#knd1-policy")
    refute has_element?(view, "#knd1-usage")
  end

  test "KND1: зеркало, подмена задания и устаревшая команда", %{conn: conn} do
    fake_node()

    Agent.update(
      :fake_node,
      &Map.merge(&1, %{
        worker: "apply-only",
        jobs: [job(8, "pending"), job(9, "failed")],
        conflict: true
      })
    )

    {:ok, view, _} = live(conn, ~p"/admin/files")
    render_async(view, 1_000)
    refute has_element?(view, "#knd1-job-9 button")

    for {id, action} <- [{"9", "retry"}, {"10", "cancel"}, {"8", "generate"}, {"8", "other"}] do
      render_click(view, "knd1_job", %{"id" => id, "action" => action})
      render_async(view, 1_000)
    end

    assert [] == Agent.get(:fake_node, &Enum.filter(&1.calls, fn call -> is_tuple(call) end))
    Agent.update(:fake_node, &Map.put(&1, :jobs, [job(11, "available")]))
    view |> element("#knd1-job-8 button") |> render_click()
    assert render_async(view, 1_000) =~ "Состояние задания"
    assert has_element?(view, "#knd1-job-11")
    assert {8, "cancel"} in Agent.get(:fake_node, & &1.calls)
    assert [] == Audit.entries(:instance, kind: "files.knd1_cancel")
  end

  test "KND1: страницы и обновление активной очереди", %{conn: conn} do
    fake_node()
    jobs = Enum.map(1..100, &job(&1, "done")) ++ [job(101, "pending")]
    Agent.update(:fake_node, &Map.put(&1, :jobs, jobs))
    {:ok, view, _} = live(conn, ~p"/admin/files")
    render_async(view, 1_000)
    refute has_element?(view, "#knd1-job-101")
    view |> element("#knd1-jobs [phx-value-dir=next]") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#knd1-job-101 [phx-value-action=cancel]")
    Agent.update(:fake_node, &Map.put(&1, :jobs, [job(1, "done"), job(101, "done")]))
    ref = :sys.get_state(view.pid).socket.assigns.poll
    assert is_reference(ref)
    send(view.pid, {:timeout, ref, :knd1})
    render_async(view, 1_000)
    assert has_element?(view, "#knd1-job-101 [phx-value-action=generate]")
    assert is_nil(:sys.get_state(view.pid).socket.assigns.poll)
    view |> element("#knd1-jobs [phx-value-dir=back]") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#knd1-job-1")
  end

  test "KND1: настройка узла, журнал и независимость публичных файлов", %{conn: conn} do
    fake_node()
    public = Kitsulan.Instance.settings().public_files
    {:ok, view, _} = live(conn, ~p"/admin/files")
    render_async(view, 1_000)
    assert has_element?(view, "#node-knd1")
    refute has_element?(view, "#knd1-jobs")
    refute has_element?(view, "#knd1-stats")

    assert view |> form("#node-knd1", %{"automatic" => true}) |> render_submit() =~
             "Настройка генерации KND1 сохранена."

    assert Agent.get(:fake_node, & &1.automatic)
    assert has_element?(view, "#node-knd1 input[checked]")
    render_submit(view, "save_knd1", %{"automatic" => "true"})

    assert [%{source: :panel, changes: %{"automatic_knd1" => [false, true]}}] =
             Audit.entries(:instance, kind: "files.knd1")

    render_submit(view, "save_knd1", %{"automatic" => "false"})
    refute Agent.get(:fake_node, & &1.automatic)
    assert Kitsulan.Instance.settings().public_files == public
  end

  test "KND1: недоступный обработчик, зеркало и старый узел", %{conn: conn} do
    fake_node()

    for {mode, worker, hint} <- [
          {:ok, "unavailable", "KITSULAN_KND1=on"},
          {:ok, "apply-only", "только применение"},
          {:legacy, nil, "Обновите Kitsunebi"}
        ] do
      Agent.update(:fake_node, &Map.merge(&1, %{mode: mode, worker: worker}))
      {:ok, view, _} = live(conn, ~p"/admin/files")
      assert render_async(view, 1_000) =~ hint
      refute has_element?(view, "#node-knd1")
      assert has_element?(view, "#node-budget")
      render_submit(view, "save_knd1", %{"automatic" => "true"})
      refute Agent.get(:fake_node, &Map.has_key?(&1, :automatic))
    end
  end

  test "бюджет узла из панели: ГиБ → байты, пусто — по умолчанию", %{conn: conn} do
    fake_node()
    {:ok, view, _html} = live(conn, ~p"/admin/files")
    render_async(view)

    assert view |> form("#node-budget", %{"budget" => "5"}) |> render_submit() =~
             "Бюджет узла сохранён."

    assert Agent.get(:fake_node, & &1.max_bytes) == 5 * 1024 * 1024 * 1024
    render_async(view)
    assert view |> element("#space") |> render() =~ "5,0 ГиБ — задан"

    view |> form("#node-budget", %{"budget" => ""}) |> render_submit()
    assert Agent.get(:fake_node, & &1.max_bytes) == nil

    assert [%{source: :panel}, %{source: :panel}] =
             Audit.entries(:instance, kind: "files.node_settings")

    {:ok, _view, html} = live(conn, ~p"/admin/journal")
    assert html =~ "Бюджет узла файлов"
    assert html =~ "узел Kitsunebi"
  end

  test "публичные релизы: выключатель, список и снятие с публикации в журнал",
       %{conn: conn} = ctx do
    fake_node()
    now = DateTime.utc_now()

    Repo.insert_all("releases", [
      %{
        guild_id: ctx.guild_id,
        name: "Сборка",
        channel_id: ctx.public,
        seq: 1,
        manifest: :binary.copy(<<7>>, 32),
        inserted_at: now,
        updated_at: now
      }
    ])

    Repo.insert_all("release_files", [
      %{
        guild_id: ctx.guild_id,
        name: "Сборка",
        seq: 1,
        blake3: :binary.copy(<<7>>, 32),
        size: 700
      },
      %{
        guild_id: ctx.guild_id,
        name: "Сборка",
        seq: 1,
        blake3: :binary.copy(<<8>>, 32),
        size: 800
      }
    ])

    {:ok, view, html} = live(conn, ~p"/admin/files")
    assert html =~ "Публичные файлы"
    releases = view |> element("#public-releases") |> render()
    assert releases =~ "Сборка"
    assert releases =~ "опубликован"

    html =
      view
      |> element(~s(#public-releases button[phx-value-name="Сборка"]))
      |> render_click()

    assert html =~ "Релиз снят с публикации."
    assert view |> element("#public-releases") |> render() =~ "снят"

    [{:pointer, token}] = for {:pointer, _} = call <- Agent.get(:fake_node, & &1.calls), do: call
    [_, claims64, _] = String.split(token, ".")
    claims = Jason.decode!(Base.url_decode64!(claims64, padding: false))
    assert %{"name" => "Сборка", "seq" => 2, "withdrawn" => true} = claims

    assert Repo.aggregate(from(r in "file_releases"), :count) == 2
    assert [entry] = Audit.entries(:instance, kind: "release.withdraw")
    assert entry.source == :panel
    assert entry.changes == %{"release" => ["Сборка", nil]}
  end

  test "очередь ядра: сколько ждёт и самая старая", %{conn: conn} do
    Repo.insert_all("file_releases", [
      %{
        namespace: "kitsulan:guild:1",
        blake3: :binary.copy(<<9>>, 32),
        inserted_at: DateTime.add(DateTime.utc_now(), -7200)
      }
    ])

    {:ok, view, _html} = live(conn, ~p"/admin/files")
    queue = view |> element("#core-queue") |> render()
    assert queue =~ "Ждут снятия ссылок"
    assert queue =~ "Самая старая"
    assert Repo.aggregate(from(r in "file_releases"), :count) == 1
  end
end
