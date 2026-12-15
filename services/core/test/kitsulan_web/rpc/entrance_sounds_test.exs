defmodule KitsulanWeb.Rpc.EntranceSoundsTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers, VoiceHelpers}
  alias Kitsulan.Voice.EntranceSounds, as: Sounds
  alias Kitsulan.Voice.V1
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  test "библиотека и приоритет областей, удаление сбрасывает выбор", ctx do
    rpc = fn method, request ->
      call(ctx.conn, "kitsulan.voice.v1.VoiceService", method, request, token: ctx.user)
    end

    {:ok, %{sound: a}} =
      rpc.("UploadEntranceSound", %V1.UploadEntranceSoundRequest{
        name: " intro ",
        wav: entrance_wav(5200)
      })

    assert a.name == "intro" and a.duration_ms == 5200
    uid = ctx.user_id
    {:ok, b} = Sounds.upload(uid, "other", entrance_wav(100))
    {:ok, _} = Sounds.choose(uid, "global", a.id)
    {:ok, _} = Sounds.choose(uid, "guilds", b.id)
    assert Sounds.selected(uid, ctx.guild_id).sound_id == b.id
    assert Sounds.selected(uid, 0).sound_id == a.id
    scope = "guild:#{ctx.guild_id}"

    {:ok, _} =
      rpc.("SelectEntranceSound", %V1.SelectEntranceSoundRequest{scope_id: scope, sound_id: a.id})

    assert Sounds.selected(uid, ctx.guild_id).sound_id == a.id

    {:ok, %{sound: %{name: "new"}}} =
      rpc.("RenameEntranceSound", %V1.RenameEntranceSoundRequest{sound_id: a.id, name: "new"})

    {:ok, %{wav: wav}} = rpc.("GetEntranceAudio", %V1.GetEntranceAudioRequest{sound_id: a.id})
    assert wav == entrance_wav(5200)
    {:ok, _} = rpc.("DeleteEntranceSound", %V1.DeleteEntranceSoundRequest{sound_id: a.id})

    {:ok, %{sounds: [only], selections: [choice]}} =
      rpc.("ListEntranceSounds", %V1.ListEntranceSoundsRequest{})

    assert only.id == b.id and choice.scope_id == "guilds"
    assert Sounds.selected(uid, ctx.guild_id).sound_id == b.id
    {:ok, _} = Sounds.choose(uid, "guilds", 0)
    assert Sounds.selected(uid, ctx.guild_id) == nil
  end

  test "проверка PCM, лимита, принадлежности и ключа", ctx do
    uid = ctx.user_id
    other = ctx.owner_id

    for wav <- ["bad", entrance_wav(99), entrance_wav(5201), entrance_wav(100) <> "x"] do
      assert {:error, %{code: :invalid_argument}} = Sounds.upload(uid, "test", wav)
    end

    {:ok, sound} = Sounds.upload(uid, "test", entrance_wav(200))
    assert {:error, _} = Sounds.choose(uid, "guild:1", sound.id)
    assert {:error, _} = Sounds.choose(other, "global", sound.id)
    assert {:error, _} = Sounds.rename(other, sound.id, "test")
    assert {:error, _} = Sounds.delete(other, sound.id)

    for ticket <- ["", Sounds.ticket(uid, sound.id), Sounds.ticket(other, 1)] do
      assert {:error, %{code: :not_found}} = Sounds.audio(other, sound.id, ticket)
    end

    for _ <- 2..8, do: assert({:ok, _} = Sounds.upload(uid, "test", entrance_wav(200)))

    assert {:error, %{reason: :entrance_sound_limit}} =
             Sounds.upload(uid, "test", entrance_wav(200))
  end

  test "30 секунд отдельно по участнику и каналу", ctx do
    assert Sounds.claim(ctx.user_id, 1, 1000)
    refute Sounds.claim(ctx.user_id, 1, 30999)
    assert Sounds.claim(ctx.user_id, 2, 2000)
    assert Sounds.claim(ctx.owner_id, 1, 2000)
    assert Sounds.claim(ctx.user_id, 1, 31000)
  end
end
