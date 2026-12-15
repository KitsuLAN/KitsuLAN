defmodule KitsulanWeb.ConnectErrorsTest do
  @moduledoc "Ошибки по Connect: причина и значения, причины полей, id запроса у INTERNAL, исключение в команде."
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Plug.Conn
  import Plug.Test

  alias Kitsulan.Common.V1, as: Common
  alias Kitsulan.Error
  alias Kitsulan.Identity.V1, as: Id

  # Свой сервис без сессии: ответы ошибок — без базы и роутера.
  defmodule Failing do
    use KitsulanWeb.Connect.Service, name: "kitsulan.test.v1.Failing"

    rpc "GetAccount", Id.GetAccountRequest, Id.GetAccountResponse, auth: :none
    rpc "Logout", Id.LogoutRequest, Id.LogoutResponse, auth: :none
    rpc "ListDevices", Id.ListDevicesRequest, Id.ListDevicesResponse, auth: :none

    def get_account(_request, _context) do
      {:error,
       Error.new(:limit_exceeded, "сообщение длиннее 4000 символов",
         reason: :message_too_long,
         params: %{max: 4000},
         field_violations: [
           Error.violation("content", "длинно", reason: :too_long, params: %{max: 4000})
         ]
       )}
    end

    def logout(_request, _context), do: {:error, Error.new(:internal, "команда гильдии упала")}
    def list_devices(_request, _context), do: raise("сломалось")
  end

  defp call(method, request_id \\ "запрос-1") do
    opts = KitsulanWeb.Connect.init(services: [Failing])
    Logger.metadata(request_id: request_id)

    conn =
      conn(:post, "/kitsulan.test.v1.Failing/#{method}", "")
      |> Map.put(:path_info, ["kitsulan.test.v1.Failing", method])
      |> put_req_header("content-type", "application/proto")
      |> KitsulanWeb.Connect.call(opts)

    body = JSON.decode!(conn.resp_body)
    [%{"value" => value} | _] = body["details"]
    {conn.status, body, Common.Error.decode(Base.decode64!(value, padding: false))}
  end

  test "причина, её значения и причины полей доходят до клиента" do
    {400, %{"code" => "failed_precondition"}, error} = call("GetAccount")

    assert error.code == :ERROR_CODE_LIMIT_EXCEEDED
    assert error.reason == :ERROR_REASON_MESSAGE_TOO_LONG
    assert error.params == %{"max" => "4000"}

    assert [
             %Common.FieldViolation{
               field: "content",
               reason: :FIELD_REASON_TOO_LONG,
               params: %{"max" => "4000"}
             }
           ] =
             error.field_violations

    assert error.request_id == ""
  end

  test "INTERNAL — с id запроса, ошибка — в журнале с ним же" do
    log = capture_log(fn -> send(self(), {:result, call("Logout", "abc123")}) end)
    assert_received {:result, {500, %{"code" => "internal"}, error}}

    assert error.request_id == "abc123"
    assert log =~ "abc123"
    refute log =~ "команда гильдии упала"
  end

  test "исключение в команде — INTERNAL с id запроса, а не обрыв" do
    log = capture_log(fn -> send(self(), {:result, call("ListDevices", "xyz789")}) end)
    assert_received {:result, {500, %{"code" => "internal", "message" => message}, error}}

    assert error.code == :ERROR_CODE_INTERNAL
    assert error.request_id == "xyz789"
    assert message =~ "id запроса"
    assert log =~ "xyz789"
    assert log =~ "RuntimeError"
    refute log =~ "сломалось"
  end
end
