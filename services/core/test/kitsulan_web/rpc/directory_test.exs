defmodule KitsulanWeb.Rpc.DirectoryTest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.Home.V1, as: H
  alias Kitsulan.{Guilds, Repo}
  alias Kitsulan.Guilds.Member
  import Ecto.Query
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup c do
    :ets.delete_all_objects(Kitsulan.RateLimit)

    {:ok, %{guild: g}} =
      call(
        c.conn,
        "kitsulan.guild.v1.GuildService",
        "CreateGuild",
        %Kitsulan.Guild.V1.CreateGuildRequest{name: "Лисы"},
        token: c.user
      )

    %{id: g.guild_id}
  end

  defp rpc(c, token, name, r),
    do: call(c.conn, "kitsulan.home.v1.HomeService", name, r, token: token)

  defp list(c, opts \\ %{}),
    do:
      rpc(
        c,
        c.owner,
        "ListDirectory",
        struct!(H.ListDirectoryRequest, Map.put_new(opts, :view, :DIRECTORY_VIEW_PUBLIC))
      )

  defp submit(c, v \\ 0) do
    rpc(c, c.user, "SubmitDirectory", %H.SubmitDirectoryRequest{
      guild_id: c.id,
      version: v,
      details: %H.DirectoryDetails{
        category: "gaming",
        language: "ru",
        description: "Игры по пятницам",
        tags: ["Клуб", "FPS"]
      }
    })
  end

  defp review(c, v, decision \\ :DIRECTORY_STATUS_APPROVED),
    do:
      rpc(c, c.owner, "ReviewDirectory", %H.ReviewDirectoryRequest{
        guild_id: c.id,
        version: v,
        decision: decision
      })

  defp pending(c) do
    assert {:ok, %{cards: [card]}} = list(c, %{view: :DIRECTORY_VIEW_PENDING})
    card.version
  end

  defp publish(c) do
    assert {:ok, _} = submit(c)
    assert {:ok, _} = review(c, pending(c))
    assert {:ok, %{cards: [card]}} = list(c)
    card.version
  end

  defp join_card(c, v, flags \\ %{}),
    do:
      rpc(
        c,
        c.owner,
        "JoinDirectory",
        struct!(H.JoinDirectoryRequest, Map.merge(%{guild_id: c.id, version: v}, flags))
      )

  test "приватность, разделение прав и повторное согласование", c do
    assert {:error, "unauthenticated", _, _} =
             call(
               c.conn,
               "kitsulan.home.v1.HomeService",
               "ListDirectory",
               %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_PUBLIC}
             )

    assert {:error, "permission_denied", _, _} =
             rpc(c, c.owner, "SubmitDirectory", %H.SubmitDirectoryRequest{guild_id: c.id})

    assert {:error, "permission_denied", _, _} =
             rpc(c, c.user, "ListDirectory", %H.ListDirectoryRequest{
               view: :DIRECTORY_VIEW_PENDING
             })

    assert {:ok, %{cards: [%{details: nil}]}} =
             rpc(c, c.user, "ListDirectory", %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_OWNED})

    assert {:ok, _} = submit(c)
    assert {:ok, %{cards: []}} = list(c)
    v = pending(c)
    assert {:error, _, _, _} = join_card(c, v)

    assert {:error, "permission_denied", _, _} =
             rpc(c, c.user, "ReviewDirectory", %H.ReviewDirectoryRequest{
               guild_id: c.id,
               version: v,
               decision: :DIRECTORY_STATUS_APPROVED
             })

    assert {:ok, _} = submit(c, v)
    assert {:error, "aborted", _, _} = review(c, v)
    assert {:ok, _} = review(c, pending(c), :DIRECTORY_STATUS_REJECTED)

    assert {:ok, %{cards: [row]}} =
             rpc(c, c.user, "ListDirectory", %H.ListDirectoryRequest{view: :DIRECTORY_VIEW_OWNED})

    assert row.status == :DIRECTORY_STATUS_REJECTED
    assert {:ok, _} = submit(c, row.version)
    assert {:ok, _} = review(c, pending(c))
    assert {:ok, %{cards: [card]}} = list(c)
    assert {:ok, _} = review(c, card.version, :DIRECTORY_STATUS_REMOVED)
    assert {:ok, %{cards: []}} = list(c)
    assert {:error, _, _, _} = join_card(c, card.version)
  end

  test "смена владельца требует согласия нового владельца", c do
    v = publish(c)
    assert {:ok, _} = join_card(c, v)
    assert {:ok, _} = Guilds.transfer_ownership(c.id, c.user_id, c.owner_id, "пароль-лисы")
    assert {:ok, %{cards: []}} = list(c)
    assert {:error, "permission_denied", _, _} = submit(c)
  end

  test "очередь соблюдает обязательный второй фактор администратора", c do
    assert {:ok, _} = submit(c)
    v = pending(c)
    assert {:ok, true} = Kitsulan.Admin.set_setting(:cli, "admin_totp_required", "on")
    assert {:error, "failed_precondition", _, _} = list(c, %{view: :DIRECTORY_VIEW_PENDING})
    assert {:error, "failed_precondition", _, _} = review(c, v)
  end

  test "бан, отзыв и изменение предупреждения закрывают вход по старой карточке", c do
    v = publish(c)
    assert {:ok, _} = Guilds.ban_member(c.id, c.user_id, c.owner_id, "test")
    assert {:ok, %{cards: [%{joinable: false}]}} = list(c)
    assert {:error, "permission_denied", _, _} = join_card(c, v)
    assert {:ok, _} = Guilds.unban_member(c.id, c.user_id, c.owner_id)
    assert {:ok, _} = Guilds.update_guild(c.id, c.user_id, %{content_warning: true})
    assert {:error, _, _, _} = join_card(c, v, %{accept_content_warning: true})
    assert {:ok, %{cards: []}} = list(c)
  end

  test "некорректная карточка не попадает в очередь", c do
    base = %H.DirectoryDetails{
      category: "gaming",
      language: "ru",
      description: "Игры по пятницам"
    }

    for attrs <- [
          %{tags: ["Клуб", "клуб"]},
          %{language: "xx!"},
          %{category: "bad"},
          %{description: "abc"},
          %{tags: ["a"]}
        ] do
      assert {:error, "invalid_argument", _, _} =
               rpc(c, c.user, "SubmitDirectory", %H.SubmitDirectoryRequest{
                 guild_id: c.id,
                 details: struct!(base, attrs)
               })
    end

    assert {:ok, %{cards: []}} = list(c, %{view: :DIRECTORY_VIEW_PENDING})
  end

  test "поиск, фильтрация, пауза, источник и отзыв", c do
    v = publish(c)

    for q <- ["лИСЫ", "ПЯТНИЦАМ", "кЛуБ"] do
      assert {:ok, %{cards: [%{joinable: true, member: false}]}} =
               list(c, %{query: q, category: "gaming", language: "RU"})
    end

    for filter <- [%{category: "music"}, %{language: "en"}, %{query: "%"}] do
      assert {:ok, %{cards: []}} = list(c, filter)
    end

    assert {:ok, _} = Guilds.update_guild(c.id, c.user_id, %{invites_paused: true})
    assert {:error, _, _, _} = join_card(c, v)
    assert {:ok, _} = Guilds.update_guild(c.id, c.user_id, %{invites_paused: false})
    assert {:ok, _} = join_card(c, v)
    assert {:ok, _} = join_card(c, v)

    assert :directory ==
             Repo.one(
               from m in Member,
                 where: m.guild_id == ^c.id and m.user_id == ^c.owner_id,
                 select: m.join_source
             )

    assert {:ok, _} =
             rpc(c, c.user, "WithdrawDirectory", %H.WithdrawDirectoryRequest{
               guild_id: c.id,
               version: v
             })

    assert {:ok, %{cards: []}} = list(c)
    assert {:error, _, _, _} = join_card(c, v)
  end

  test "для каждой отметки нужно подтверждение, смена имени снимает публикацию", c do
    assert {:ok, _} =
             Guilds.update_guild(c.id, c.user_id, %{
               nsfw: true,
               content_warning: true,
               content_warning_text: "Предупреждение"
             })

    v = publish(c)

    for flags <- [%{}, %{accept_nsfw: true}, %{accept_content_warning: true}] do
      assert {:error, "invalid_argument", _, _} = join_card(c, v, flags)
    end

    assert {:ok, _} = join_card(c, v, %{accept_nsfw: true, accept_content_warning: true})
    assert {:ok, _} = Guilds.update_guild(c.id, c.user_id, %{name: "Новое имя"})
    assert {:ok, %{cards: []}} = list(c)
  end
end
