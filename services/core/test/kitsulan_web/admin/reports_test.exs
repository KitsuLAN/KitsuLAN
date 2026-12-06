defmodule KitsulanWeb.Admin.ReportsTest do
  @moduledoc """
  Р365: «Жалобы» панели администратора — очередь (срочные первыми, отбор, счётчик в меню), карточка
  (ответы словами формы, снимок), решение, заметки, удаление сообщения и жалобы с записью в журнал
  инстанса, жалобы в карточках человека и сообщества.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Kitsulan.{Audit, Instance, Repo}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Store
  alias Kitsulan.Reports
  alias Kitsulan.Reports.{Flows, Report, Review}
  alias KitsulanWeb.Admin.Text

  @guilds "kitsulan.guild.v1.GuildService"

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  # Лиса вступает и пишет в «общий»; владелец (администратор) жалуется на её сообщение (спам) и на
  # неё саму (тревога за безопасность — срочная).
  setup %{conn: conn} = ctx do
    on_exit(fn -> Instance.settings_changed() end)

    {:ok, %{invite: invite}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: ctx.guild_id},
        token: ctx.owner
      )

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: invite.code},
        token: ctx.user
      )

    send!(conn, ctx.user, ctx.public, "привет")
    bad = send!(conn, ctx.user, ctx.public, "плохое сообщение")

    {:ok, spam} =
      report(ctx.owner_id, {:message, %{channel_id: ctx.public, message_id: bad}}, [
        {"root_message", "spam"}
      ])

    {:ok, worry} =
      report(ctx.owner_id, {:user, %{user_id: ctx.user_id, guild_id: 0}}, [
        {"user_start", "profile"},
        {"profile_parts", ["profile_text"]},
        {"root_user", "something_else"},
        {"something_else_user", "self_harm"},
        {"crisis_support", nil},
        {"self_harm_profile", "worried"}
      ])

    %{
      conn: Plug.Test.init_test_session(conn, %{"admin_token" => ctx.owner}),
      bad: bad,
      spam: spam,
      worry: worry
    }
  end

  defp send!(conn, token, channel_id, content) do
    request = %M.SendMessageRequest{channel_id: channel_id, content: content}

    {:ok, %{message: message}} =
      call(conn, "kitsulan.message.v1.MessageService", "SendMessage", request, token: token)

    message.message_id
  end

  defp report(reporter_id, {kind, _} = target, path) do
    steps =
      for {screen, answer} <- path do
        case answer do
          items when is_list(items) -> %{screen_id: screen, option_id: nil, item_ids: items}
          option -> %{screen_id: screen, option_id: option, item_ids: nil}
        end
      end

    Reports.submit(reporter_id, target, Flows.revision(kind, nil), steps, "ru")
  end

  test "подписи всех причин каталога — по-русски" do
    assert Enum.sort(Text.report_reasons()) == Enum.sort(Flows.reasons())
  end

  test "очередь: срочные первыми, счётчик в меню, отбор", %{conn: conn} = ctx do
    {:ok, view, html} = live(conn, ~p"/admin/reports")
    assert html =~ "ждут решения: 2"

    {urgent, _} = :binary.match(html, "report-#{ctx.worry.id}")
    {plain, _} = :binary.match(html, "report-#{ctx.spam.id}")
    assert urgent < plain

    row = view |> element("#report-#{ctx.spam.id}") |> render()
    assert row =~ "Спам"
    assert row =~ "плохое сообщение"
    assert row =~ "@fox"
    assert view |> element("#report-#{ctx.worry.id}") |> render() =~ "срочно"

    view |> form("#reports-filter", %{"target" => "message"}) |> render_change()
    assert_patch(view, ~p"/admin/reports?#{[status: "pending", target: "message"]}")
    assert has_element?(view, "#report-#{ctx.spam.id}")
    refute has_element?(view, "#report-#{ctx.worry.id}")

    view |> form("#reports-filter", %{"target" => "", "urgent" => "true"}) |> render_change()
    assert has_element?(view, "#report-#{ctx.worry.id}")
    refute has_element?(view, "#report-#{ctx.spam.id}")

    {:ok, _view, html} = live(conn, ~p"/admin/reports?#{[user: ctx.user_id]}")
    assert html =~ "Только на человека fox."

    {:ok, _view, html} = live(conn, ~p"/admin/reports?#{[status: "resolved"]}")
    assert html =~ "Жалоб нет."
  end

  test "карточка: ответы словами формы, снимок; удалить сообщение, заметка, решение — в журнал",
       %{conn: conn} = ctx do
    {:ok, view, html} = live(conn, ~p"/admin/reports/#{ctx.spam.id}")
    assert html =~ "Жалоба на сообщение"
    assert html =~ Flows.text("report_flow.screen.root_message.title", "ru", "Нора")
    assert html =~ Flows.text("report_flow.label.spam", "ru", "Нора")

    reported = view |> element("#evidence-#{ctx.bad}") |> render()

    # Текст — как написан, без пробелов шаблона (в `whitespace-pre-wrap` они видны).
    assert reported =~ ">плохое сообщение</p>"
    assert reported =~ "на это жалуются"
    assert render(view) =~ "привет"

    assert view |> element("#delete-message") |> render_click() =~ "Сообщение удалено."
    assert Store.found(ctx.public, [ctx.bad]) == []
    reported = view |> element("#evidence-#{ctx.bad}") |> render()
    assert reported =~ "плохое сообщение"
    assert reported =~ "уже удалено"
    refute has_element?(view, "#delete-message")

    assert view |> form("#report-note", %{"body" => "  проверил  "}) |> render_submit() =~
             "Заметка добавлена."

    assert render(view) =~ "проверил"

    assert view |> form("#report-note", %{"body" => "   "}) |> render_submit() =~ "пустая заметка"

    assert view |> element("button", "Меры приняты") |> render_click() =~ "Жалоба решена."
    assert %Report{resolution: :actioned, resolved_by_id: by} = Repo.get(Report, ctx.spam.id)
    assert by == ctx.owner_id
    assert Review.pending_count() == 1
    refute has_element?(view, "button", "Меры приняты")

    assert {:error, %{code: :conflict, reason: :version_changed}} =
             Review.resolve({:panel, ctx.owner_id}, ctx.spam.id, :duplicate)

    assert [%{changes: %{"resolution" => [nil, "actioned"]}, target_id: target}] =
             Audit.entries(:instance, kind: "report.resolve")

    assert target == ctx.spam.id
    assert [_] = Audit.entries(:instance, kind: "report.note")
    assert [_] = Audit.entries(:instance, kind: "report.message_delete")

    {:ok, _view, journal} = live(conn, ~p"/admin/journal")
    assert journal =~ "Жалоба решена"
    assert journal =~ "Заметка к жалобе"
    assert journal =~ "Сообщение удалено по жалобе"
    assert journal =~ ~s(href="/admin/reports/#{ctx.spam.id}")
  end

  test "карточки человека и сообщества; удаление жалобы — с заметками и в журнал",
       %{conn: conn} = ctx do
    {:ok, _view, person} = live(conn, ~p"/admin/people/#{ctx.user_id}")
    assert person =~ "Жалобы на человека"
    assert person =~ "brief-report-#{ctx.spam.id}"
    assert person =~ "brief-report-#{ctx.worry.id}"
    assert person =~ "Тревога за безопасность человека"

    {:ok, _view, guild} = live(conn, ~p"/admin/guilds/#{ctx.guild_id}")
    assert guild =~ "brief-report-#{ctx.spam.id}"
    refute guild =~ "brief-report-#{ctx.worry.id}"

    {:ok, _note} = Review.add_note({:panel, ctx.owner_id}, ctx.worry.id, "заметка")

    {:ok, view, html} = live(conn, ~p"/admin/reports/#{ctx.worry.id}")
    assert html =~ "Жалоба на человека"
    assert html =~ "срочно"
    assert has_element?(view, "#report-profile")
    refute has_element?(view, "#delete-message")

    {:ok, _view, html} =
      view |> element("#delete-report") |> render_click() |> follow_redirect(conn)

    assert html =~ "Жалоба удалена."
    assert Repo.get(Report, ctx.worry.id) == nil
    assert Repo.aggregate(Kitsulan.Reports.Note, :count) == 0

    assert [%{changes: %{"target" => ["user", nil], "reason" => ["wellbeing_concern", nil]}}] =
             Audit.entries(:instance, kind: "report.delete")

    {:ok, _view, html} = live(conn, ~p"/admin/reports/#{ctx.worry.id}")
    assert html =~ "Жалобы нет"
  end

  test "удаление жалобы отпускает файлы снимка через очередь", ctx do
    files = [%{"ns" => "guild:1", "blake3" => String.duplicate("a", 64)}]
    {1, _} = Repo.update_all(from(r in Report, where: r.id == ^ctx.spam.id), set: [files: files])

    :ok = Review.delete({:panel, ctx.owner_id}, ctx.spam.id)
    assert Repo.aggregate("file_releases", :count) == 1
    assert {:error, %{code: :not_found}} = Review.delete({:panel, ctx.owner_id}, ctx.spam.id)
  end

  test "уборка: решённые старше срока — со снимком и файлами; нерешённые и свежие остаются",
       ctx do
    old = DateTime.add(DateTime.utc_now(), -366 * 86_400, :second)
    files = [%{"ns" => "guild:1", "blake3" => String.duplicate("b", 64)}]

    {1, _} =
      Repo.update_all(from(r in Report, where: r.id == ^ctx.spam.id),
        set: [resolution: :no_violation, resolved_at: old, files: files]
      )

    {1, _} =
      Repo.update_all(from(r in Report, where: r.id == ^ctx.worry.id), set: [inserted_at: old])

    {:ok, _note} = Review.add_note({:panel, ctx.owner_id}, ctx.spam.id, "старая")

    assert Review.sweep() == 1
    assert Repo.get(Report, ctx.spam.id) == nil
    assert Repo.get(Report, ctx.worry.id)
    assert Repo.aggregate(Kitsulan.Reports.Note, :count) == 0
    assert Repo.aggregate("file_releases", :count) == 1

    # Срок длиннее — решённая вчера остаётся.
    :ok = Review.resolve({:panel, ctx.owner_id}, ctx.worry.id, :actioned)
    assert Review.sweep() == 0
  end

  test "настройки жалоб: срок и адрес правил — в журнал; адрес правил меняет форму", %{conn: conn} do
    assert Reports.flow(:user, "ru").guidelines_url == nil

    {:ok, view, _html} = live(conn, ~p"/admin/settings")

    assert view
           |> form("#reports-form", %{"report_retention_days" => "30", "rules_url" => "ftp://x"})
           |> render_submit() =~ "адрес http(s)"

    view
    |> form("#reports-form", %{
      "report_retention_days" => "30",
      "rules_url" => "https://example.org/rules"
    })
    |> render_submit()

    assert %{report_retention_days: 30, rules_url: "https://example.org/rules"} =
             Instance.settings()

    assert Reports.flow(:user, "ru").guidelines_url == "https://example.org/rules"

    changes = for entry <- Audit.entries(:instance, kind: "instance.settings"), do: entry.changes
    assert %{"report_retention_days" => [365, 30]} in changes
    assert %{"rules_url" => ["", "https://example.org/rules"]} in changes
  end
end
