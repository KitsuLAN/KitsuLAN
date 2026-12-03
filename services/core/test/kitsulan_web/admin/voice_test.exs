defmodule KitsulanWeb.Admin.VoiceTest do
  @moduledoc """
  Р341: «Голос» панели администратора — «Основной» только для чтения, добавление узла с кодом
  настройки, выключатели и удаление с записью в журнал инстанса.
  """
  use KitsulanWeb.ConnCase, async: false

  import KitsulanWeb.{GatewayHelpers, RpcHelpers, VoiceHelpers}
  import Phoenix.LiveViewTest

  alias Kitsulan.Audit
  alias Kitsulan.Voice.Nodes

  setup [:put_client_ip, :reset_runtime, :gateway_world, :fake_livekit]

  setup %{conn: conn, owner: token} do
    %{conn: Plug.Test.init_test_session(conn, %{"admin_token" => token})}
  end

  test "добавить узел — код настройки; выключить, «все звонки», удалить — в журнал", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/admin/voice")
    assert html =~ "Основной"
    refute html =~ "Новый код"

    html =
      view
      |> form("#voice-node-form", %{
        "name" => "Германия",
        "emoji" => "🇩🇪",
        "url" => "https://de.voice.example",
        "api_url" => "",
        "e2ee_only" => "true",
        "core_url" => "https://chat.example.org"
      })
      |> render_submit()

    [node] = Enum.reject(Nodes.all(), & &1.builtin)
    assert html =~ "Код настройки узла «Германия»"

    assert html =~
             "deploy/voice-node/setup.sh " <> Nodes.setup_code(node, "https://chat.example.org")

    assert view |> element("#voice-node-#{node.id}") |> render() =~ "только зашифрованные"

    view |> element("#voice-node-#{node.id} button", "Выключить") |> render_click()
    view |> element("#voice-node-#{node.id} button", "Пускать все звонки") |> render_click()
    updated = Nodes.get(node.id)
    refute updated.enabled or updated.e2ee_only

    view |> element("#voice-node-#{node.id} button", "Удалить") |> render_click()
    assert Nodes.get(node.id) == nil

    kinds =
      Audit.entries(:instance)
      |> Enum.map(& &1.kind)
      |> Enum.filter(&String.starts_with?(&1, "voice_node."))

    assert Enum.sort(kinds) ==
             ~w(voice_node.create voice_node.delete voice_node.update voice_node.update)

    # Ошибка формы — сообщением, узла нет.
    html =
      view
      |> form("#voice-node-form", %{
        "name" => "Плохой",
        "url" => "ftp://x",
        "core_url" => "https://a"
      })
      |> render_submit()

    assert html =~ "адрес вида https://voice.example.org"
    assert Enum.reject(Nodes.all(), & &1.builtin) == []
  end
end
