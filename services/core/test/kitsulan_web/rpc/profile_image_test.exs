# Поддельный Kitsunebi для картинок профиля: ответ на ссылку — по первым двум знакам BLAKE3.
defmodule KitsulanWeb.Rpc.ProfileFakeKitsunebi do
  @moduledoc false
  use Plug.Router

  plug :match
  plug :dispatch

  @files %{
    "aa" => {"image/png", 1234},
    "bb" => {"image/gif", 5000},
    "cc" => {"application/zip", 100},
    "dd" => {"image/png", 20 * 1024 * 1024}
  }

  post "/v1/ns/:ns/blob/:hex/:action" do
    Agent.update(:fake_profile_kitsunebi, &[{action, ns, hex} | &1])

    case Map.get(@files, String.slice(hex, 0, 2)) do
      nil ->
        send_resp(conn, 404, "")

      {mime, size} ->
        body = Jason.encode!(%{size: size, mime: mime, refs: 1, meta: %{}})
        conn |> put_resp_content_type("application/json") |> send_resp(200, body)
    end
  end
end

defmodule KitsulanWeb.Rpc.ProfileImageTest do
  @moduledoc "Аватар и баннер (30.11, Р22): паспорт, билет, ссылки в Kitsunebi, снятие заменённых."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Repo
  alias KitsulanWeb.GatewayClient, as: Client

  @identity "kitsulan.identity.v1.IdentityService"
  @png Base.decode16!(String.duplicate("aa", 32), case: :lower)
  @gif Base.decode16!(String.duplicate("bb", 32), case: :lower)
  @zip Base.decode16!(String.duplicate("cc", 32), case: :lower)
  @huge Base.decode16!(String.duplicate("dd", 32), case: :lower)
  @missing Base.decode16!(String.duplicate("00", 32), case: :lower)

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world, :fake_kitsunebi]

  defp fake_kitsunebi(_ctx) do
    {:ok, _} = Agent.start_link(fn -> [] end, name: :fake_profile_kitsunebi)

    {:ok, server} =
      Bandit.start_link(plug: KitsulanWeb.Rpc.ProfileFakeKitsunebi, port: 0, startup_log: false)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")
    on_exit(fn -> Application.put_env(:kitsulan, :files_url, previous) end)
    :ok
  end

  defp calls, do: Agent.get(:fake_profile_kitsunebi, &Enum.reverse/1)

  defp claims(passport) do
    [_h, p, _s] = String.split(passport, ".")
    Jason.decode!(Base.url_decode64!(p, padding: false))
  end

  defp save_profile(conn, token, fields),
    do:
      call(conn, @identity, "UpdateProfile", struct(Id.UpdateProfileRequest, fields),
        token: token
      )

  defp user_updated(client) do
    {client, %GW.ServerFrame{kind: {:event, %{kind: {:user_updated, event}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:user_updated, _}}}}, &1),
        2_000
      )

    {client, event.user}
  end

  defp released do
    Repo.all(from r in "file_releases", select: {r.namespace, r.blake3})
  end

  test "паспорт загрузки и билет — неймспейс kitsulan:instance, предел 10 МиБ",
       %{conn: conn} = ctx do
    request = fn kind, size ->
      call(
        conn,
        @identity,
        "RequestProfileImageUpload",
        %Id.RequestProfileImageUploadRequest{kind: kind, size_bytes: size},
        token: ctx.user
      )
    end

    assert {:error, "invalid_argument", %{field_violations: [%{field: "kind"}]}, _} =
             request.(:PROFILE_IMAGE_KIND_UNSPECIFIED, 100)

    assert {:error, "invalid_argument", %{field_violations: [%{field: "size_bytes"}]}, _} =
             request.(:PROFILE_IMAGE_KIND_AVATAR, 10 * 1024 * 1024 + 1)

    {:ok, upload} = request.(:PROFILE_IMAGE_KIND_AVATAR, 2048)
    assert String.ends_with?(upload.upload_url, "/v1/ns/kitsulan:instance/blob")

    assert %{"namespace" => "kitsulan:instance", "action" => "cas:upload", "max_bytes" => 2048} =
             claims(upload.passport)

    # Читать — любому человеку инстанса, весь неймспейс.
    {:ok, ticket} =
      call(conn, @identity, "GetProfileImagesTicket", %Id.GetProfileImagesTicketRequest{},
        token: ctx.owner
      )

    assert String.ends_with?(ticket.ticket.blob_url, "/v1/ns/kitsulan:instance/blob")

    assert %{"namespace" => "kitsulan:instance", "action" => "cas:download", "resource" => "*"} =
             claims(ticket.ticket.passport)

    # И сразу в `Synced` — до первой отрисовки людей у клиента.
    {_client, synced, _hello} = sync(ctx.port, ctx.user)
    assert synced.profile_images.blob_url == ticket.ticket.blob_url
  end

  test "аватар и баннер: ссылка на новую, проверка картинки, заменённая — в очередь снятия",
       %{conn: conn, port: port} = ctx do
    {phone, _, _} = sync(port, ctx.user)

    {:ok, %{user: user}} = save_profile(conn, ctx.user, avatar_blake3: @png)
    assert user.avatar_blake3 == @png
    assert {"ref", "kitsulan:instance", String.duplicate("aa", 32)} in calls()
    {_phone, seen} = user_updated(phone)
    assert seen.avatar_blake3 == @png

    {:ok, %{user: user}} = save_profile(conn, ctx.user, banner_blake3: @gif)
    assert {user.avatar_blake3, user.banner_blake3} == {@png, @gif}

    # Не картинка и слишком большая — отказ у поля, ссылка снята; аватар прежний.
    for bad <- [@zip, @huge] do
      assert {:error, "invalid_argument", %{field_violations: [%{field: "avatar_blake3"}]}, _} =
               save_profile(conn, ctx.user, avatar_blake3: bad)

      hex = Base.encode16(bad, case: :lower)
      assert {"unref", "kitsulan:instance", hex} in calls()
    end

    assert {:error, "invalid_argument", %{field_violations: [%{field: "avatar_blake3"}]}, _} =
             save_profile(conn, ctx.user, avatar_blake3: @missing)

    assert {:error, "invalid_argument", _, _} =
             save_profile(conn, ctx.user, avatar_blake3: "короткий")

    assert released() == []

    # Убрать аватар — его файл в очередь снятия ссылок; баннер на месте.
    {:ok, %{user: user}} = save_profile(conn, ctx.user, avatar_blake3: "")
    assert {user.avatar_blake3, user.banner_blake3} == {"", @gif}
    assert released() == [{"kitsulan:instance", @png}]
  end

  test "имя занято — запись не прошла, ссылка на новую картинку снята", %{conn: conn} = ctx do
    assert {:error, "already_exists", _, _} =
             save_profile(conn, ctx.user, username: "owner", avatar_blake3: @png)

    assert released() == [{"kitsulan:instance", @png}]
  end
end
