defmodule KitsulanWeb.Rpc.UserNotesTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Gateway.V1, as: GW
  alias Kitsulan.Identity.V1, as: Id
  alias KitsulanWeb.GatewayClient, as: Client

  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp save(ctx, target, note) do
    call(
      ctx.conn,
      "kitsulan.identity.v1.IdentityService",
      "SetUserNote",
      %Id.SetUserNoteRequest{target_id: target, note: note},
      token: ctx.user
    )
  end

  defp receive_note(client) do
    {client, %GW.ServerFrame{kind: {:event, %{kind: {:user_note_updated, note}}}}} =
      Client.recv_until(
        client,
        &match?(%GW.ServerFrame{kind: {:event, %{kind: {:user_note_updated, _}}}}, &1),
        2000
      )

    {client, note}
  end

  test "заметка только у автора, обновления на втором устройстве и после частичного Sync", ctx do
    {phone, initial, _} = sync(ctx.port, ctx.user)
    assert initial.user_notes == []
    target = ctx.owner_id
    assert {:ok, _} = save(ctx, target, "  Нора\nпо пятницам  ")
    {phone, first} = receive_note(phone)
    assert %GW.UserNote{target_id: ^target, note: "Нора\nпо пятницам"} = first
    {viewer, other, _} = sync(ctx.port, ctx.owner)
    assert other.user_notes == []
    assert {:ok, _} = save(ctx, target, "игрок")
    {phone, edited} = receive_note(phone)
    assert edited.note == "игрок"

    {_, again, _} =
      sync(ctx.port, ctx.user, :PRESENCE_STATUS_UNSPECIFIED, %{
        account_version: initial.account_version
      })

    assert again.user_notes == [edited]
    assert {:ok, _} = save(ctx, target, "  ")
    assert {_, %GW.UserNote{target_id: ^target, note: ""}} = receive_note(phone)
    assert {:ok, _} = save(ctx, target, "")
    {_, final, _} = sync(ctx.port, ctx.user)
    assert final.user_notes == []

    assert {_, :timeout} =
             Client.recv_until(
               viewer,
               &match?(%GW.ServerFrame{kind: {:event, %{kind: {:user_note_updated, _}}}}, &1),
               150
             )
  end

  test "предел, неизвестный профиль и независимость заметок о себе", ctx do
    text = String.duplicate("я", 256)
    assert {:ok, _} = save(ctx, ctx.user_id, text)
    assert {:error, "invalid_argument", _, _} = save(ctx, ctx.user_id, text <> "я")
    assert {:error, "invalid_argument", _, _} = save(ctx, ctx.user_id, <<0>>)
    assert {:error, "invalid_argument", _, _} = save(ctx, 0, "заметка")
    assert {:error, "not_found", _, _} = save(ctx, 1, "заметка")
    assert {:ok, _} = save(ctx, ctx.owner_id, "другая")
    assert Kitsulan.Identity.UserNotes.get(ctx.user_id, ctx.user_id) == text
    assert Kitsulan.Identity.UserNotes.get(ctx.owner_id, ctx.owner_id) == ""
  end
end
