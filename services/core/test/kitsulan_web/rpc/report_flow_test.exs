# Поддельный Kitsunebi для жалоб: хеш на «f» — большой файл (60 МиБ), копии которого на узле уже нет;
# остальные — маленькие. Помнит, что у него просили.
defmodule KitsulanWeb.Rpc.FakeReportNode do
  @moduledoc false
  use Plug.Router

  plug :match
  plug Plug.Parsers, parsers: [:json], json_decoder: Jason
  plug :dispatch

  post "/v1/ns/:ns/blob/:hex/:action" do
    Agent.update(:fake_report_node, &[{action, ns, hex, conn.body_params} | &1])
    big = String.starts_with?(hex, "f")

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      200,
      Jason.encode!(%{
        size: if(big, do: 60 * 1024 * 1024, else: 1234),
        mime: "image/png",
        refs: 1,
        meta: %{},
        on_node: not big
      })
    )
  end
end

defmodule KitsulanWeb.Rpc.ReportFlowTest do
  @moduledoc "Р365: `ReportService` — форма жалобы и подача: доступ, снимок, ссылки на файлы, повторы, пределы."
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.RpcHelpers

  alias Kitsulan.{Guilds, Instance, Repo, Snowflake}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Report.V1, as: R
  alias Kitsulan.Reports.{Flows, Report}

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"
  @reports "kitsulan.report.v1.ReportService"
  @small String.duplicate("a", 64)
  @big String.duplicate("f", 64)

  setup :put_client_ip

  setup do
    {:ok, _} = Agent.start_link(fn -> [] end, name: :fake_report_node)

    {:ok, server} =
      Bandit.start_link(plug: KitsulanWeb.Rpc.FakeReportNode, port: 0, startup_log: false)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")

    on_exit(fn ->
      Application.put_env(:kitsulan, :files_url, previous)
      Instance.settings_changed()

      for {_, pid, _, _} <- DynamicSupervisor.which_children(Guilds.Supervisor) do
        DynamicSupervisor.terminate_child(Guilds.Supervisor, pid)
      end
    end)
  end

  # Владелец — с сообществами «Нора» (#общий) и «Чужая» (#закрытый); пожаловавшийся — только в «Норе».
  setup %{conn: conn} do
    {:ok, setup} =
      call(
        conn,
        "kitsulan.instance.v1.InstanceService",
        "SetupInstance",
        %Inst.SetupInstanceRequest{
          setup_code: SetupCode.issue(),
          instance_name: "Нора",
          admin_username: "owner",
          admin_password: "пароль-владельца"
        }
      )

    owner = setup.session.token
    {guild_id, [channel_id]} = guild(conn, owner, "Нора", ["общий"])
    {other_guild, [other_channel]} = guild(conn, owner, "Чужая", ["закрытый"])

    {:ok, %{invite: invite}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: guild_id},
        token: owner
      )

    {:ok, reader} =
      call(conn, "kitsulan.identity.v1.IdentityService", "Register", %Id.RegisterRequest{
        username: "reader",
        password: "пароль-читателя",
        instance_invite: invite.code
      })

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
        token: reader.session.token
      )

    {:ok,
     %{
       owner: owner,
       owner_id: setup.admin.user_id,
       reader: reader.session.token,
       reader_id: reader.user.user_id,
       guild_id: guild_id,
       channel_id: channel_id,
       other_guild: other_guild,
       other_channel: other_channel
     }}
  end

  defp guild(conn, token, name, channels) do
    {:ok, %{guild: guild}} =
      call(
        conn,
        @guilds,
        "CreateGuild",
        %G.CreateGuildRequest{
          name: name,
          initial_channels:
            for(c <- channels, do: %G.InitialChannel{kind: :CHANNEL_KIND_TEXT, name: c})
        },
        token: token
      )

    :ok = quiet_joins(conn, guild.guild_id, token)
    {:ok, state} = Guilds.state(guild.guild_id)
    by_name = Map.new(state.channels, fn {id, c} -> {c.name, id} end)
    {guild.guild_id, Enum.map(channels, &by_name[&1])}
  end

  defp send!(conn, token, channel_id, content, files \\ []) do
    request = %M.SendMessageRequest{
      channel_id: channel_id,
      content: content,
      attachments:
        for(
          hex <- files,
          do: %M.AttachmentRef{blake3: Base.decode16!(hex, case: :lower), file_name: "f.png"}
        )
    }

    {:ok, %{message: message}} = call(conn, @messages, "SendMessage", request, token: token)
    message.message_id
  end

  defp step(screen, option), do: %R.ReportFlowStep{screen_id: screen, option_id: option}

  @spam [{"root_message", "spam"}]
  @threat [{"root_message", "abuse"}, {"abuse", "threat"}, {"threat", "violent_threat"}]

  defp submit(conn, token, target, path, opts \\ []) do
    kind =
      case target do
        {:message, _} -> :message
        {:user, _} -> :user
        {:guild, _} -> :guild
      end

    request = %R.SubmitReportRequest{
      target: target,
      revision_hash: Keyword.get(opts, :revision, Flows.revision(kind, nil)),
      steps:
        Enum.map(path, fn
          {screen, items} when is_list(items) ->
            %R.ReportFlowStep{screen_id: screen, item_ids: items}

          {screen, option} ->
            step(screen, option)
        end),
      locale: "ru"
    }

    call(conn, @reports, "SubmitReport", request, token: token)
  end

  defp message(channel_id, message_id),
    do: {:message, %R.MessageReportTarget{channel_id: channel_id, message_id: message_id}}

  @user_path [
    {"user_start", "profile"},
    {"profile_parts", ["name"]},
    {"root_user", "spam"},
    {"spam_profile", "fake_account"}
  ]
  @guild_path [
    {"community_parts", ["name"]},
    {"root_guild", "spam"},
    {"spam_kind_guild", "spam_messages"}
  ]

  defp refs(hex),
    do: :fake_report_node |> Agent.get(& &1) |> Enum.count(&match?({"ref", _, ^hex, _}, &1))

  test "форма: язык, версия, ссылка на правила из настроек инстанса", ctx do
    get = fn target, locale ->
      {:ok, flow} =
        call(
          ctx.conn,
          @reports,
          "GetReportFlow",
          %R.GetReportFlowRequest{target_type: target, locale: locale},
          token: ctx.reader
        )

      flow
    end

    flow = get.(:REPORT_TARGET_TYPE_MESSAGE, "ru")
    assert flow.target_type == :REPORT_TARGET_TYPE_MESSAGE
    assert flow.locale == "ru"
    assert flow.start_screen_id == "root_message"
    assert flow.revision_hash == Flows.revision(:message, nil)
    assert flow.guidelines_url == ""

    root = Enum.find(flow.screens, &(&1.id == "root_message"))
    spam = Enum.find(root.options, &(&1.id == "spam"))
    assert spam.outcome.outcome == {:reason, "spam"}
    dislike = Enum.find(root.options, &(&1.id == "dislike"))
    assert dislike.outcome.outcome == {:end, %R.ReportFlowEnd{notice_id: ""}}

    private = Enum.find(flow.screens, &(&1.id == "private_info"))
    assert private.checklist.min_checked == 1
    assert private.checklist.outcome.outcome == {:reason, "doxxing"}
    assert get.(:REPORT_TARGET_TYPE_MESSAGE, "en-US").locale == "en-US"

    user = get.(:REPORT_TARGET_TYPE_USER, "ru")
    start = Enum.find(user.screens, &(&1.id == "user_start"))
    refute Enum.any?(start.options, &(&1.id == "learn_more"))

    Repo.update_all(Instance.Settings, set: [rules_url: "https://example.org/rules"])
    Instance.settings_changed()

    linked = get.(:REPORT_TARGET_TYPE_USER, "ru")
    assert linked.guidelines_url == "https://example.org/rules"
    assert linked.revision_hash != user.revision_hash
    start = Enum.find(linked.screens, &(&1.id == "user_start"))
    learn_more = Enum.find(start.options, &(&1.id == "learn_more"))
    assert learn_more.outcome.outcome == {:url, "https://example.org/rules"}
    assert learn_more.label =~ "Нора"

    assert {:error, "invalid_argument", _, _} =
             call(ctx.conn, @reports, "GetReportFlow", %R.GetReportFlowRequest{},
               token: ctx.reader
             )
  end

  test "жалоба на сообщение: снимок окна глазами пожаловавшегося, ссылки на файлы, повтор", ctx do
    # Большой файл обычного участника держится на узле сроком (у администратора — закрепом).
    first = send!(ctx.conn, ctx.owner, ctx.channel_id, "раз")
    reported = send!(ctx.conn, ctx.reader, ctx.channel_id, "плохое", [@small, @big])
    last = send!(ctx.conn, ctx.owner, ctx.channel_id, "три")
    assert refs(@small) == 1

    {:ok, response} = submit(ctx.conn, ctx.owner, message(ctx.channel_id, reported), @spam)
    assert response.report_id > 0
    assert response.reported_at_ms > 0

    report = Repo.get!(Report, response.report_id)
    assert report.target == :message
    assert report.reporter_id == ctx.owner_id
    assert report.reported_user_id == ctx.reader_id

    assert {report.guild_id, report.channel_id, report.message_id} ==
             {ctx.guild_id, ctx.channel_id, reported}

    assert {report.reason, report.urgent, report.locale} == {"spam", false, "ru"}
    assert report.steps == [%{"screen_id" => "root_message", "option_id" => "spam"}]
    assert report.resolved_at == nil

    evidence = report.evidence
    assert Enum.map(evidence["messages"], & &1["id"]) == [first, reported, last]
    assert Enum.map(evidence["messages"], & &1["reported"]) == [false, true, false]
    assert evidence["channel"] == %{"id" => ctx.channel_id, "direct" => false, "name" => "общий"}
    assert evidence["guild"]["name"] == "Нора"
    assert evidence["profile"]["username"] == "reader"
    assert evidence["profile"]["member"]["guild_id"] == ctx.guild_id

    assert Map.keys(evidence["users"]) |> Enum.sort() ==
             Enum.sort(["#{ctx.owner_id}", "#{ctx.reader_id}"])

    [small, big] = Enum.at(evidence["messages"], 1)["attachments"]
    assert small["blake3"] == @small and small["kept"] == true and not Map.has_key?(small, "copy")

    # Большой файл без копии на узле — только торрентом; удержание — с прежним сроком.
    assert big["blake3"] == @big and big["kept"] == true and big["copy"] == false

    assert [{"hold", _, @big, %{"until" => until}} | _] =
             :fake_report_node
             |> Agent.get(& &1)
             |> Enum.filter(&match?({"hold", _, @big, _}, &1))

    assert until == big["node_until"]

    # Ссылки жалобы — по одной на файл, поверх ссылок сообщения.
    assert refs(@small) == 2
    assert refs(@big) == 2

    assert Enum.sort_by(report.files, & &1["blake3"]) == [
             %{"ns" => "kitsulan:guild:#{ctx.guild_id}", "blake3" => @small},
             %{"ns" => "kitsulan:guild:#{ctx.guild_id}", "blake3" => @big}
           ]

    assert {:error, "already_exists", %{reason: :ERROR_REASON_REPORT_EXISTS}, _} =
             submit(ctx.conn, ctx.owner, message(ctx.channel_id, reported), @spam)

    # Повтор срочной — прежняя жалоба, без ошибки; снимок не снимается, ссылок на файлы нет.
    assert {:ok, %{report_id: same}} =
             submit(ctx.conn, ctx.owner, message(ctx.channel_id, reported), @threat)

    assert same == response.report_id
    assert Repo.aggregate(Report, :count) == 1
    assert refs(@small) == 2
    assert Repo.aggregate("file_releases", :count) == 0
  end

  test "сообщение: своё, системное, чужой канал, нет такого", ctx do
    own = send!(ctx.conn, ctx.reader, ctx.channel_id, "моё")

    assert {:error, "invalid_argument", %{field_violations: [%{field: "message_id"}]}, _} =
             submit(ctx.conn, ctx.reader, message(ctx.channel_id, own), @spam)

    hidden = send!(ctx.conn, ctx.owner, ctx.other_channel, "тайное")

    assert {:error, "not_found", _, _} =
             submit(ctx.conn, ctx.reader, message(ctx.other_channel, hidden), @spam)

    assert {:error, "not_found", _, _} =
             submit(ctx.conn, ctx.reader, message(ctx.channel_id, own + 1), @spam)

    assert {:error, "not_found", _, _} =
             submit(ctx.conn, ctx.reader, message(987_654_321, own), @spam)
  end

  test "жалоба на человека: не на себя; сообщество — где пожаловавшийся состоит", ctx do
    user = fn user_id, guild_id ->
      {:user, %R.UserReportTarget{user_id: user_id, guild_id: guild_id}}
    end

    assert {:error, "invalid_argument", %{field_violations: [%{field: "user_id"}]}, _} =
             submit(ctx.conn, ctx.reader, user.(ctx.reader_id, 0), @user_path)

    assert {:error, "not_found", _, _} =
             submit(ctx.conn, ctx.reader, user.(ctx.owner_id, ctx.other_guild), @user_path)

    assert {:error, "not_found", _, _} =
             submit(ctx.conn, ctx.reader, user.(123_456, 0), @user_path)

    {:ok, %{report_id: id}} =
      submit(ctx.conn, ctx.reader, user.(ctx.owner_id, ctx.guild_id), @user_path)

    report = Repo.get!(Report, id)

    assert {report.target, report.reported_user_id, report.guild_id} ==
             {:user, ctx.owner_id, ctx.guild_id}

    assert report.reason == "fake_account"
    assert report.evidence["profile"]["username"] == "owner"
    assert report.evidence["profile"]["member"]["guild_id"] == ctx.guild_id
    assert report.evidence["guild"]["id"] == ctx.guild_id
    assert report.steps |> Enum.at(1) == %{"screen_id" => "profile_parts", "item_ids" => ["name"]}

    assert {:error, "already_exists", %{reason: :ERROR_REASON_REPORT_EXISTS}, _} =
             submit(ctx.conn, ctx.reader, user.(ctx.owner_id, 0), @user_path)

    # Повтор за сутки — по человеку; вчерашняя жалоба уже не мешает.
    Repo.update_all(Report, set: [inserted_at: DateTime.add(DateTime.utc_now(), -2, :day)])
    assert {:ok, _} = submit(ctx.conn, ctx.reader, user.(ctx.owner_id, 0), @user_path)
  end

  test "жалоба на сообщество: не на своё; участник, инвайт или нет", ctx do
    guild = fn guild_id, code ->
      {:guild, %R.GuildReportTarget{guild_id: guild_id, invite_code: code}}
    end

    assert {:error, "invalid_argument", %{field_violations: [%{field: "guild_id"}]}, _} =
             submit(ctx.conn, ctx.owner, guild.(ctx.guild_id, ""), @guild_path)

    assert {:error, "not_found", _, _} =
             submit(ctx.conn, ctx.reader, guild.(ctx.other_guild, ""), @guild_path)

    {:ok, %{report_id: id}} = submit(ctx.conn, ctx.reader, guild.(ctx.guild_id, ""), @guild_path)
    report = Repo.get!(Report, id)

    assert {report.target, report.guild_id, report.reported_user_id} ==
             {:guild, ctx.guild_id, nil}

    assert report.evidence["guild"]["name"] == "Нора"
    assert report.evidence["guild"]["owner_id"] == ctx.owner_id

    {:ok, %{invite: invite}} =
      call(ctx.conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.other_guild},
        token: ctx.owner
      )

    {:ok, %{report_id: id}} =
      submit(ctx.conn, ctx.reader, guild.(ctx.other_guild, invite.code), @guild_path)

    assert Repo.get!(Report, id).invite_code == invite.code
  end

  test "путь не по форме: номер шага; форма изменилась", ctx do
    reported = send!(ctx.conn, ctx.owner, ctx.channel_id, "плохое")

    assert {:error, "invalid_argument", %{field_violations: [%{field: "steps.1"}]}, _} =
             submit(ctx.conn, ctx.reader, message(ctx.channel_id, reported), [
               {"root_message", "abuse"},
               {"abuse", "nope"}
             ])

    assert {:error, "aborted", %{reason: :ERROR_REASON_REPORT_FLOW_OUTDATED}, _} =
             submit(
               ctx.conn,
               ctx.reader,
               message(ctx.channel_id, reported),
               [{"abuse", "threat"}],
               revision: "0000000000000000"
             )

    assert Repo.aggregate(Report, :count) == 0
  end

  test "пределы за час: сто жалоб человека, двадцать на сообщение; срочная — мимо пределов",
       ctx do
    reported = send!(ctx.conn, ctx.owner, ctx.channel_id, "плохое")
    other = send!(ctx.conn, ctx.owner, ctx.channel_id, "тоже плохое")

    filed = fn reporter_id, count, extra ->
      now = DateTime.utc_now()

      rows =
        for _ <- 1..count do
          Map.merge(
            %{
              id: Snowflake.next_id(),
              target: :message,
              reporter_id: reporter_id,
              reason: "spam",
              urgent: false,
              revision_hash: "x",
              locale: "ru",
              steps: [],
              evidence: %{},
              files: [],
              inserted_at: now
            },
            extra
          )
        end

      Repo.insert_all(Report, rows)
    end

    # Двадцать жалоб на сообщение от других — предел сообщения.
    filed.(ctx.owner_id, 20, %{message_id: reported, channel_id: ctx.channel_id})

    assert {:error, "resource_exhausted", %{reason: :ERROR_REASON_TOO_FREQUENT}, _} =
             submit(ctx.conn, ctx.reader, message(ctx.channel_id, reported), @spam)

    # Сто жалоб человека за час (давние не считаются) — предел человека.
    filed.(ctx.reader_id, 100, %{inserted_at: DateTime.add(DateTime.utc_now(), -2, :hour)})
    assert {:ok, _} = submit(ctx.conn, ctx.reader, message(ctx.channel_id, other), @spam)
    filed.(ctx.reader_id, 99, %{})

    assert {:error, "resource_exhausted", %{retry_after_ms: retry}, _} =
             submit(
               ctx.conn,
               ctx.reader,
               {:guild, %R.GuildReportTarget{guild_id: ctx.guild_id}},
               @guild_path
             )

    assert retry > 3_500_000

    # Срочная — без пределов.
    assert {:ok, _} = submit(ctx.conn, ctx.reader, message(ctx.channel_id, reported), @threat)
  end
end
