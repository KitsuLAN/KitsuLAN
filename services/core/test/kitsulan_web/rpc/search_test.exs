defmodule KitsulanWeb.Rpc.SearchTest do
  @moduledoc "Д12, Р156, Р309, Р310: поиск по сообщениям — словоформы, части слов, фильтры, права, план."
  use KitsulanWeb.ConnCase, async: false

  import Ecto.Query
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}

  alias Kitsulan.Direct.V1, as: D
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.{Message, Search, Store}
  alias Kitsulan.Repo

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

  test "files: kinds, names and extensions come from the attachment rows (R311)",
       %{conn: conn} = ctx do
    file = fn name, mime ->
      %{
        "ns" => "kitsulan:guild:#{ctx.guild_id}",
        "blake3" => String.duplicate("ab", 32),
        "name" => name,
        "size" => 10,
        "mime" => mime
      }
    end

    for {content, attachments} <- [
          {"картинка", [file.("cat.PNG", "image/png")]},
          {"архив и звук",
           [file.("modpack-v2.zip", "application/zip"), file.("song.ogg", "audio/ogg")]},
          {"без файлов", []}
        ] do
      fields = %{
        channel_id: ctx.public,
        author_id: ctx.owner_id,
        content: content,
        attachments: attachments
      }

      %{message: _} = Store.send!(fields, ctx.guild_id)
    end

    assert Enum.sort(found(conn, ctx.user, guild(ctx, has: [:SEARCH_HAS_FILE]))) ==
             ["архив и звук", "картинка"]

    assert found(conn, ctx.user, guild(ctx, has: [:SEARCH_HAS_IMAGE])) == ["картинка"]
    assert found(conn, ctx.user, guild(ctx, has: [:SEARCH_HAS_SOUND])) == ["архив и звук"]
    assert found(conn, ctx.user, guild(ctx, has: [:SEARCH_HAS_VIDEO])) == []
    assert found(conn, ctx.user, guild(ctx, filenames: ["modpack"])) == ["архив и звук"]
    assert found(conn, ctx.user, guild(ctx, extensions: ["png"])) == ["картинка"]

    assert found(conn, ctx.user, guild(ctx, has: [:SEARCH_HAS_FILE], exclude_extensions: ["zip"])) ==
             ["картинка"]

    # Сообщение читает вложения списком по порядку — как их отдаёт протокол.
    {:ok, page} =
      call(
        conn,
        @messages,
        "GetHistory",
        %M.GetHistoryRequest{channel_id: ctx.public},
        token: ctx.user
      )

    assert [["modpack-v2.zip", "song.ogg"]] =
             for(
               m <- page.messages,
               m.content == "архив и звук",
               do: Enum.map(m.attachments, & &1.file_name)
             )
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

  test "short words by their start, release names, and excluded mentions keep the rest",
       %{conn: conn} = ctx do
    %{message: release} = say(conn, ctx.owner, ctx.public, "вышла версия")
    say(conn, ctx.owner, ctx.public, "загружаем карты")
    say(conn, ctx.owner, ctx.public, "привет <@#{ctx.user_id}>")

    # Название, версия и заметки релиза ищутся вместе с текстом сообщения.
    Repo.update_all(
      from(m in Message, where: m.channel_id == ^ctx.public and m.id == ^release.message_id),
      set: [release: %{"name" => "Сборка модов", "version" => "1.2", "notes" => "хотфикс"}]
    )

    assert found(conn, ctx.user, guild(ctx, text: "сборки")) == ["вышла версия"]
    assert found(conn, ctx.user, guild(ctx, text: "хотфикс")) == ["вышла версия"]
    # Короче трёх букв — с начала слова.
    assert found(conn, ctx.user, guild(ctx, text: "за")) == ["загружаем карты"]
    assert found(conn, ctx.user, guild(ctx, text: "ем")) == []

    # Пустой список упоминаний хранится как NULL: исключение не теряет сообщения без упоминаний.
    assert Enum.sort(found(conn, ctx.user, guild(ctx, exclude_mention_user_ids: [ctx.user_id]))) ==
             ["вышла версия", "загружаем карты"]
  end

  # Запрос ядра с параметрами — как его шлёт Ecto; `generic` — общий план, который Postgres берёт
  # после пяти повторов подготовленного запроса.
  defp plan(channel_ids, fields, generic) do
    request =
      Map.merge(
        %{
          text: "",
          phrases: [],
          author_types: [],
          exclude_author_types: [],
          author_ids: [],
          exclude_author_ids: [],
          mention_user_ids: [],
          exclude_mention_user_ids: [],
          mention_everyone: false,
          pinned: nil,
          has: [],
          exclude_has: [],
          link_hosts: [],
          exclude_link_hosts: [],
          filenames: [],
          exclude_filenames: [],
          extensions: [],
          exclude_extensions: [],
          embed_kinds: [],
          exclude_embed_kinds: [],
          embed_sites: [],
          exclude_embed_sites: [],
          min_id: 0,
          max_id: 0,
          sort: :time,
          ascending: false
        },
        fields
      )

    {sql, params} = Repo.to_sql(:all, channel_ids |> Search.query(request) |> limit(25))
    if generic, do: Repo.query!("SET LOCAL plan_cache_mode = force_generic_plan")
    %{rows: [[plan]]} = Repo.query!("EXPLAIN (FORMAT JSON) " <> sql, params)
    Jason.encode!(plan)
  end

  test "the index picks the first 25 itself: words, relevance, filters only, generic plan", ctx do
    channels = [ctx.public, ctx.secret]

    for {fields, generic} <- [
          {%{text: "сервер загру"}, false},
          {%{text: "сервер", sort: :relevance}, false},
          {%{has: [:file], author_ids: [ctx.owner_id], pinned: true}, false},
          {%{text: "сервер", mention_user_ids: [ctx.user_id]}, true},
          {%{text: "сервер", exclude_mention_user_ids: [ctx.user_id]}, false},
          {%{filenames: ["modpack"], exclude_extensions: ["zip"]}, true}
        ] do
      plan = plan(channels, fields, generic)
      assert plan =~ "ParadeDB", "#{inspect(fields)}: #{plan}"
      assert plan =~ "TopKScanExecState", "#{inspect(fields)}: #{plan}"
    end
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
