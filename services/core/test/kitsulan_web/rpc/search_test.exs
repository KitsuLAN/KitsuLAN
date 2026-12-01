defmodule KitsulanWeb.Rpc.SearchTest do
  @moduledoc "Д12, Р156, Р309: поиск по сообщениям — словоформы, части слов, фильтры, права."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Message.V1, as: M

  @messages "kitsulan.message.v1.MessageService"

  setup [:put_client_ip, :reset_runtime, :gateway_world]

  defp search(conn, token, fields) do
    request = struct(%M.SearchMessagesRequest{}, fields)
    call(conn, @messages, "SearchMessages", request, token: token)
  end

  defp found(conn, token, fields) do
    {:ok, response} = search(conn, token, fields)
    Enum.map(response.messages, & &1.content)
  end

  defp guild(ctx, fields),
    do: Keyword.merge([scope: :SEARCH_SCOPE_GUILD, guild_id: ctx.guild_id], fields)

  test "words are found by their forms, Russian and English, and by their start",
       %{conn: conn} = ctx do
    say(conn, ctx.owner, ctx.public, "Загружаем файлы модов на сервер")
    say(conn, ctx.owner, ctx.public, "uploading files for the Running server")
    say(conn, ctx.owner, ctx.public, "совсем про другое")

    assert found(conn, ctx.user, guild(ctx, text: "файл")) == ["Загружаем файлы модов на сервер"]
    assert found(conn, ctx.user, guild(ctx, text: "загру")) == ["Загружаем файлы модов на сервер"]

    assert found(conn, ctx.user, guild(ctx, text: "upload")) == [
             "uploading files for the Running server"
           ]

    # Все слова — и «файлы», и «мод».
    assert found(conn, ctx.user, guild(ctx, text: "файлы мод")) == [
             "Загружаем файлы модов на сервер"
           ]

    assert found(conn, ctx.user, guild(ctx, text: "файлы upload")) == []

    # Стоп-слова словаря («на», «for the») в колонке не хранятся: они не мешают найти остальные.
    assert found(conn, ctx.user, guild(ctx, text: "файлы на сервер")) == [
             "Загружаем файлы модов на сервер"
           ]

    assert found(conn, ctx.user, guild(ctx, text: "files for the server")) == [
             "uploading files for the Running server"
           ]

    # Фраза — слова подряд.
    assert found(conn, ctx.user, guild(ctx, phrases: ["файлы модов"])) == [
             "Загружаем файлы модов на сервер"
           ]

    assert found(conn, ctx.user, guild(ctx, phrases: ["модов файлы"])) == []
  end

  test "from three letters a word is found inside other words: names, addresses",
       %{conn: conn} = ctx do
    say(conn, ctx.owner, ctx.public, "качайте modpack-v2.zip с kitsunebi.example.org")
    say(conn, ctx.owner, ctx.public, "ничего похожего")

    for part <- ["sunebi", "zip", "modpack-v2", "example.org"],
        do:
          assert(
            found(conn, ctx.user, guild(ctx, text: part)) == [
              "качайте modpack-v2.zip с kitsunebi.example.org"
            ]
          )

    # Знаки `%` и `_` — буквально, не шаблон.
    assert found(conn, ctx.user, guild(ctx, text: "%%%")) == []
  end

  test "only readable channels: the hidden one is searched by its owner only",
       %{conn: conn} = ctx do
    say(conn, ctx.owner, ctx.public, "секрет на виду")
    say(conn, ctx.owner, ctx.secret, "секрет в тайном")

    assert found(conn, ctx.user, guild(ctx, text: "секрет")) == ["секрет на виду"]

    assert Enum.sort(found(conn, ctx.owner, guild(ctx, text: "секрет"))) ==
             ["секрет в тайном", "секрет на виду"]

    # Назвать тайный канал прямо — отказ.
    assert {:error, "invalid_argument", _, _} =
             search(conn, ctx.user, channel_ids: [ctx.secret], text: "секрет")

    assert found(conn, ctx.owner, channel_ids: [ctx.secret], text: "секрет") == [
             "секрет в тайном"
           ]

    assert found(conn, ctx.owner, guild(ctx, text: "секрет", exclude_channel_ids: [ctx.secret])) ==
             ["секрет на виду"]
  end

  test "filters: author, mention, link, pin, id bounds, order", %{conn: conn} = ctx do
    %{message: first} = say(conn, ctx.owner, ctx.public, "первое от владельца")
    say(conn, ctx.user, ctx.public, "второе от лисы, смотри https://chat.example.org/r/1")
    %{message: third} = say(conn, ctx.owner, ctx.public, "третье <@#{ctx.user_id}>")

    assert found(conn, ctx.user, guild(ctx, author_ids: [ctx.user_id])) == [
             "второе от лисы, смотри https://chat.example.org/r/1"
           ]

    assert length(found(conn, ctx.user, guild(ctx, exclude_author_ids: [ctx.user_id]))) == 2

    assert found(conn, ctx.user, guild(ctx, mention_user_ids: [ctx.user_id])) == [
             "третье <@#{ctx.user_id}>"
           ]

    assert found(conn, ctx.user, guild(ctx, has: [:SEARCH_HAS_LINK])) == [
             "второе от лисы, смотри https://chat.example.org/r/1"
           ]

    assert found(conn, ctx.user, guild(ctx, link_hosts: ["example.org"])) == [
             "второе от лисы, смотри https://chat.example.org/r/1"
           ]

    assert found(conn, ctx.user, guild(ctx, link_hosts: ["other.org"])) == []

    {:ok, _} =
      call(
        conn,
        @messages,
        "PinMessage",
        %M.PinMessageRequest{channel_id: ctx.public, message_id: first.message_id},
        token: ctx.owner
      )

    assert found(conn, ctx.user, guild(ctx, pinned: true)) == ["первое от владельца"]

    # Границы по id — «до» и «после»; порядок — новые первыми или старые.
    assert found(conn, ctx.user, guild(ctx, max_id: third.message_id, min_id: first.message_id)) ==
             [
               "второе от лисы, смотри https://chat.example.org/r/1"
             ]

    assert hd(found(conn, ctx.user, guild(ctx, []))) == "третье <@#{ctx.user_id}>"
    assert hd(found(conn, ctx.user, guild(ctx, ascending: true))) == "первое от владельца"
  end

  test "link previews: by kind and by site", %{conn: conn} = ctx do
    %{message: article} = say(conn, ctx.owner, ctx.public, "статья https://news.example/a")
    %{message: picture} = say(conn, ctx.owner, ctx.public, "картинка https://img.example/b.png")
    say(conn, ctx.owner, ctx.public, "без превью")

    # Превью собирает `Kitsulan.Messages.Embeds` из сети — здесь они записаны сразу.
    preview = fn message, kind, site ->
      Kitsulan.Repo.update_all(
        from(m in Kitsulan.Messages.Message,
          where: m.channel_id == ^ctx.public and m.id == ^message.message_id
        ),
        set: [embeds: [%{"kind" => kind, "url" => "https://x", "site_name" => site}]]
      )
    end

    preview.(article, "article", "News Example")
    preview.(picture, "image", "img.example")

    assert found(conn, ctx.user, guild(ctx, embed_kinds: [:EMBED_KIND_ARTICLE])) == [
             "статья https://news.example/a"
           ]

    assert found(conn, ctx.user, guild(ctx, embed_sites: ["news example"])) == [
             "статья https://news.example/a"
           ]

    assert found(
             conn,
             ctx.user,
             guild(ctx, has: [:SEARCH_HAS_EMBED], exclude_embed_kinds: [:EMBED_KIND_ARTICLE])
           ) ==
             ["картинка https://img.example/b.png"]

    assert length(found(conn, ctx.user, guild(ctx, exclude_embed_sites: ["IMG.example"]))) == 2
  end

  test "pages and the total", %{conn: conn} = ctx do
    for i <- 1..7, do: say(conn, ctx.owner, ctx.public, "страница #{i}")

    {:ok, page} = search(conn, ctx.user, guild(ctx, text: "страница", limit: 3, page: 2))
    assert {page.total, page.total_capped} == {7, false}
    assert Enum.map(page.messages, & &1.content) == ["страница 4", "страница 3", "страница 2"]
    assert Enum.all?(page.messages, &(&1.guild_id == ctx.guild_id))
    assert Enum.any?(page.users, &(&1.user_id == ctx.owner_id))
  end

  test "direct channels are searched by their participants", %{conn: conn} = ctx do
    {:ok, %{channel: channel}} =
      call(
        conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %D.OpenDirectChannelRequest{user_id: ctx.user_id},
        token: ctx.owner
      )

    say(conn, ctx.owner, channel.channel_id, "личное слово")
    say(conn, ctx.owner, ctx.public, "общее слово")

    assert found(conn, ctx.user, scope: :SEARCH_SCOPE_DIRECT, text: "слово") == ["личное слово"]

    assert Enum.sort(found(conn, ctx.user, scope: :SEARCH_SCOPE_ALL, text: "слово")) == [
             "личное слово",
             "общее слово"
           ]

    assert found(conn, ctx.user, scope: :SEARCH_SCOPE_GUILDS, text: "слово") == ["общее слово"]
  end
end
