# Поддельный узел файлов для новостей (Р359): ссылки и копии, помнит, что просили.
defmodule KitsulanWeb.Rpc.FakeNewsNode do
  @moduledoc false
  use Plug.Router

  plug :match
  plug :dispatch

  @gone String.duplicate("9", 64)

  def gone, do: @gone

  post "/v1/ns/:ns/blob/:hex/:action" do
    [token] = get_req_header(conn, "kitsunebi-passport")
    [_, payload, _] = String.split(token, ".")
    claims = Jason.decode!(Base.url_decode64!(payload, padding: false))
    Agent.update(:fake_news_node, &[{action, ns, hex, claims["from"]} | &1])

    if action == "copy" and hex == @gone do
      send_resp(conn, 410, "")
    else
      body = %{size: 1234, mime: "image/png", refs: 1, meta: %{width: 640, height: 480}}
      conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(body))
    end
  end
end

defmodule KitsulanWeb.Rpc.NewsFlowTest do
  use KitsulanWeb.ConnCase, async: false

  import Bitwise
  import Ecto.Query
  import KitsulanWeb.RpcHelpers
  import Phoenix.LiveViewTest

  alias Kitsulan.{Guilds, Repo}
  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Identity.V1, as: Id
  alias Kitsulan.Instance.SetupCode
  alias Kitsulan.Instance.V1, as: Inst
  alias Kitsulan.Message.V1, as: M
  alias Kitsulan.Messages.Store
  alias Kitsulan.News.{Delivery, Follow}
  alias Kitsulan.Reports
  alias Kitsulan.Reports.{Flows, Report}

  @guilds "kitsulan.guild.v1.GuildService"
  @messages "kitsulan.message.v1.MessageService"

  setup :put_client_ip

  setup do
    {:ok, _} = Agent.start_link(fn -> [] end, name: :fake_news_node)

    {:ok, server} =
      Bandit.start_link(plug: KitsulanWeb.Rpc.FakeNewsNode, port: 0, startup_log: false)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    previous = Application.get_env(:kitsulan, :files_url)
    Application.put_env(:kitsulan, :files_url, "http://127.0.0.1:#{port}")

    on_exit(fn ->
      Application.put_env(:kitsulan, :files_url, previous)

      for {_, pid, _, _} <- DynamicSupervisor.which_children(Guilds.Supervisor) do
        DynamicSupervisor.terminate_child(Guilds.Supervisor, pid)
      end
    end)
  end

  # Владелец; сообщество «Вести» с #новости (новостной) и сообщество «Нора» с #лента; читатель — в обоих.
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
    {source_guild, [news, chat]} = guild(conn, owner, "Вести", ["новости", "общий"])
    {target_guild, [feed, other]} = guild(conn, owner, "Нора", ["лента", "болталка"])

    {:ok, _} =
      call(
        conn,
        @guilds,
        "UpdateChannel",
        %G.UpdateChannelRequest{
          guild_id: source_guild,
          channel_id: news,
          kind: :CHANNEL_KIND_NEWS
        },
        token: owner
      )

    {:ok, %{invite: invite}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: source_guild},
        token: owner
      )

    {:ok, reader} =
      call(conn, "kitsulan.identity.v1.IdentityService", "Register", %Id.RegisterRequest{
        username: "reader",
        password: "пароль-читателя",
        instance_invite: invite.code
      })

    {:ok, %{invite: second}} =
      call(conn, @guilds, "CreateInvite", %G.CreateInviteRequest{guild_id: target_guild},
        token: owner
      )

    {:ok, _} =
      call(conn, @guilds, "JoinByInvite", %G.JoinByInviteRequest{code: second.code},
        token: reader.session.token
      )

    {:ok,
     %{
       owner: owner,
       owner_id: setup.admin.user_id,
       reader: reader.session.token,
       reader_id: reader.user.user_id,
       source_guild: source_guild,
       news: news,
       chat: chat,
       target_guild: target_guild,
       feed: feed,
       other: other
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

  defp follow(conn, ctx, opts \\ []) do
    call(
      conn,
      @guilds,
      "FollowChannel",
      %G.FollowChannelRequest{
        channel_id: Keyword.get(opts, :source, ctx.news),
        target_channel_id: Keyword.get(opts, :target, ctx.feed)
      },
      token: Keyword.get(opts, :token, ctx.owner)
    )
  end

  defp send!(conn, ctx, content, opts \\ []) do
    request = %M.SendMessageRequest{
      channel_id: Keyword.get(opts, :channel_id, ctx.news),
      content: content,
      attachments:
        for(
          hex <- Keyword.get(opts, :files, []),
          do: %M.AttachmentRef{blake3: Base.decode16!(hex, case: :lower), file_name: "f.png"}
        )
    }

    {:ok, %{message: message}} =
      call(conn, @messages, "SendMessage", request, token: Keyword.get(opts, :token, ctx.owner))

    message
  end

  defp publish(conn, ctx, message, token \\ nil) do
    call(
      conn,
      @messages,
      "PublishMessage",
      %M.PublishMessageRequest{channel_id: message.channel_id, message_id: message.message_id},
      token: token || ctx.owner
    )
  end

  defp history(conn, channel_id, token) do
    {:ok, %{messages: messages}} =
      call(conn, @messages, "GetHistory", %M.GetHistoryRequest{channel_id: channel_id},
        token: token
      )

    messages
  end

  defp copies(conn, ctx, channel_id \\ nil) do
    conn
    |> history(channel_id || ctx.feed, ctx.owner)
    |> Enum.filter(& &1.crosspost)
  end

  defp reason({:error, _code, %{reason: reason}, _conn}), do: reason

  test "a text channel becomes news and back; a following channel stays text",
       %{conn: conn} = ctx do
    {:ok, state} = Guilds.state(ctx.source_guild)
    assert state.channels[ctx.news].kind == :news
    {:ok, %{follow: _}} = follow(conn, ctx)

    # Подписанный канал новостным не становится.
    assert :ERROR_REASON_CHANNEL_FOLLOWS_OTHERS =
             conn
             |> call(
               @guilds,
               "UpdateChannel",
               %G.UpdateChannelRequest{
                 guild_id: ctx.target_guild,
                 channel_id: ctx.feed,
                 kind: :CHANNEL_KIND_NEWS
               },
               token: ctx.owner
             )
             |> reason()

    # Голосовой новостным не становится.
    assert {:error, "invalid_argument", _, _} =
             call(
               conn,
               @guilds,
               "UpdateChannel",
               %G.UpdateChannelRequest{
                 guild_id: ctx.target_guild,
                 channel_id: ctx.other,
                 kind: :CHANNEL_KIND_VOICE
               },
               token: ctx.owner
             )

    # Новостной стал текстовым — подписки на него ушли.
    {:ok, %{channel: channel}} =
      call(
        conn,
        @guilds,
        "UpdateChannel",
        %G.UpdateChannelRequest{
          guild_id: ctx.source_guild,
          channel_id: ctx.news,
          kind: :CHANNEL_KIND_TEXT
        },
        token: ctx.owner
      )

    assert channel.kind == :CHANNEL_KIND_TEXT
    assert Repo.aggregate(Follow, :count) == 0
  end

  test "following: manage_webhooks in a text target, sees the source, 18+, once, at most 15",
       %{conn: conn} = ctx do
    # Читатель видит новости, но вебхуками в «Норе» не управляет.
    assert {:error, "permission_denied", _, _} = follow(conn, ctx, token: ctx.reader)

    # Новостной сам не подписывается; подписывают только на новостной.
    assert {:error, "invalid_argument", _, _} = follow(conn, ctx, target: ctx.news)
    assert {:error, "invalid_argument", _, _} = follow(conn, ctx, source: ctx.chat)

    {:ok, %{follow: f}} = follow(conn, ctx)

    assert {f.source_guild_name, f.source_channel_name, f.channel_id, f.creator_id} ==
             {"Вести", "новости", ctx.feed, ctx.owner_id}

    assert :ERROR_REASON_ALREADY_FOLLOWING = conn |> follow(ctx) |> reason()

    # В канал-получатель — сообщение о подписке.
    assert [%M.Message{kind: :MESSAGE_KIND_CHANNEL_FOLLOW, follow: info, author_id: author}] =
             history(conn, ctx.feed, ctx.reader)

    assert {info.guild_name, info.channel_name, author} == {"Вести", "новости", ctx.owner_id}

    {:ok, %{follows: [listed]}} =
      call(
        conn,
        @guilds,
        "ListChannelFollows",
        %G.ListChannelFollowsRequest{channel_id: ctx.feed},
        token: ctx.owner
      )

    assert listed.follow_id == f.follow_id

    assert {:error, "permission_denied", _, _} =
             call(
               conn,
               @guilds,
               "ListChannelFollows",
               %G.ListChannelFollowsRequest{channel_id: ctx.feed},
               token: ctx.reader
             )

    # Из 18+ — только в 18+.
    {:ok, _} =
      call(
        conn,
        @guilds,
        "UpdateChannel",
        %G.UpdateChannelRequest{guild_id: ctx.source_guild, channel_id: ctx.news, nsfw: true},
        token: ctx.owner
      )

    assert {:error, "permission_denied", _, _} = follow(conn, ctx, target: ctx.other)

    # Не больше 15 подписок на канал: ещё 14 новостных каналов — и 16-я подписка лишняя.
    {:ok, _} =
      call(
        conn,
        @guilds,
        "UpdateChannel",
        %G.UpdateChannelRequest{guild_id: ctx.source_guild, channel_id: ctx.news, nsfw: false},
        token: ctx.owner
      )

    sources =
      for n <- 1..15 do
        {:ok, %{channel: c}} =
          call(
            conn,
            @guilds,
            "CreateChannel",
            %G.CreateChannelRequest{
              guild_id: ctx.source_guild,
              kind: :CHANNEL_KIND_NEWS,
              name: "лента-#{n}"
            },
            token: ctx.owner
          )

        c.channel_id
      end

    {extra, [last]} = Enum.split(sources, 14)
    for source <- extra, do: {:ok, _} = follow(conn, ctx, source: source)
    assert :ERROR_REASON_FOLLOW_LIMIT = conn |> follow(ctx, source: last) |> reason()
  end

  test "publishing: own or with manage_messages, plain messages only, once, 10 an hour",
       %{conn: conn} = ctx do
    {:ok, _} = follow(conn, ctx)
    theirs = send!(conn, ctx, "от читателя", token: ctx.reader)
    mine = send!(conn, ctx, "от владельца")

    # Чужое — с manage_messages; у читателя его нет, у владельца — есть.
    assert {:error, "permission_denied", _, _} = publish(conn, ctx, mine, ctx.reader)
    {:ok, %{pts: pts, message: published}} = publish(conn, ctx, theirs)
    assert pts > 0 and published.published

    # Второй раз — без изменений.
    assert {:ok, %{pts: 0}} = publish(conn, ctx, theirs)

    # В обычном канале не публикуют.
    plain = send!(conn, ctx, "в общем", channel_id: ctx.chat)
    assert {:error, "invalid_argument", _, _} = publish(conn, ctx, plain)

    # Ответ не публикуют.
    {:ok, %{message: reply}} =
      call(
        conn,
        @messages,
        "SendMessage",
        %M.SendMessageRequest{
          channel_id: ctx.news,
          content: "ответ",
          reply_to_id: mine.message_id
        },
        token: ctx.owner
      )

    assert {:error, "invalid_argument", _, _} = publish(conn, ctx, reply)

    # Не больше 10 в час на канал: одна уже есть.
    for n <- 1..9, do: {:ok, _} = publish(conn, ctx, send!(conn, ctx, "новость #{n}"))

    assert :ERROR_REASON_PUBLISH_RATE =
             conn |> publish(ctx, send!(conn, ctx, "лишняя")) |> reason()
  end

  test "a published message reaches the follower: a copy without author, files copied, roles by name",
       %{conn: conn} = ctx do
    {:ok, _} = follow(conn, ctx)

    {:ok, %{role: role}} =
      call(
        conn,
        @guilds,
        "CreateRole",
        %G.CreateRoleRequest{guild_id: ctx.source_guild, name: "Модераторы"},
        token: ctx.owner
      )

    file = String.duplicate("a", 64)
    gone = KitsulanWeb.Rpc.FakeNewsNode.gone()

    source =
      send!(conn, ctx, "Внимание <@&#{role.role_id}> и <@#{ctx.reader_id}>!", files: [file, gone])

    {:ok, _} = publish(conn, ctx, source)
    # Неопубликованное не доставляется.
    send!(conn, ctx, "черновик")
    assert Delivery.drain() == 1

    assert [copy] = copies(conn, ctx)
    assert copy.author_id == 0

    request = %M.SearchMessagesRequest{
      channel_ids: [ctx.feed],
      author_types: [:SEARCH_AUTHOR_TYPE_WEBHOOK]
    }

    assert {:ok, %{messages: [result]}} =
             call(conn, @messages, "SearchMessages", request, token: ctx.owner)

    assert result.message_id == copy.message_id

    # Подписку оформил владелец, только её публикации приходят от вебхука.
    assert {:ok, %{messages: [%{kind: :MESSAGE_KIND_CHANNEL_FOLLOW} = notice]}} =
             call(
               conn,
               @messages,
               "SearchMessages",
               %{request | author_types: [:SEARCH_AUTHOR_TYPE_USER]},
               token: ctx.owner
             )

    assert notice.author_id == ctx.owner_id
    assert copy.content == "Внимание @Модераторы и <@#{ctx.reader_id}>!"

    assert {copy.mention_user_ids, copy.mention_role_ids, copy.mention_everyone} ==
             {[], [], false}

    # Файл, оставшийся только торрентом, в копию не идёт.
    assert [%M.Attachment{blake3: copied}] = copy.attachments
    assert Base.encode16(copied, case: :lower) == file

    assert {copy.crosspost.guild_name, copy.crosspost.channel_name, copy.crosspost.message_id} ==
             {"Вести", "новости", source.message_id}

    calls = Agent.get(:fake_news_node, & &1)
    target = "kitsulan:guild:#{ctx.target_guild}"
    assert {"copy", target, file, "kitsulan:guild:#{ctx.source_guild}"} in calls

    # Повтор очереди копий не множит.
    assert Delivery.drain() == 0
    assert [_] = copies(conn, ctx)
  end

  test "edits, a removed file and deletion reach the copy; published edits 3 an hour",
       %{conn: conn} = ctx do
    {:ok, _} = follow(conn, ctx)
    [one, two] = [String.duplicate("a", 64), String.duplicate("b", 64)]
    source = send!(conn, ctx, "первая версия", files: [one, two])
    {:ok, _} = publish(conn, ctx, source)
    Delivery.drain()

    edit = fn text ->
      call(
        conn,
        @messages,
        "EditMessage",
        %M.EditMessageRequest{channel_id: ctx.news, message_id: source.message_id, content: text},
        token: ctx.owner
      )
    end

    {:ok, _} = edit.("вторая версия")

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteAttachment",
        %M.DeleteAttachmentRequest{
          channel_id: ctx.news,
          message_id: source.message_id,
          index: 0,
          blake3: Base.decode16!(one, case: :lower)
        },
        token: ctx.owner
      )

    Delivery.drain()
    assert [copy] = copies(conn, ctx)
    assert copy.content == "вторая версия" and copy.edited_at_ms > 0
    assert [%M.Attachment{blake3: left}] = copy.attachments
    assert Base.encode16(left, case: :lower) == two

    # Две правки уже были; третья — последняя в этом часу.
    {:ok, _} = edit.("третья версия")
    assert :ERROR_REASON_PUBLISH_RATE = edit.("четвёртая") |> reason()

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.news, message_ids: [source.message_id]},
        token: ctx.owner
      )

    Delivery.drain()
    assert [gone] = copies(conn, ctx)
    assert gone.crosspost.source_deleted
    assert {gone.content, gone.attachments, gone.embeds} == {"", [], []}

    # Ссылка на файл копии снята через очередь.
    assert Repo.aggregate(
             from(r in "file_releases",
               where: r.namespace == ^"kitsulan:guild:#{ctx.target_guild}"
             ),
             :count
           ) >= 1
  end

  test "after unfollowing, edits stay behind but deletion still reaches; no view — no delivery",
       %{conn: conn} = ctx do
    {:ok, %{follow: f}} = follow(conn, ctx)
    source = send!(conn, ctx, "до отписки")
    {:ok, _} = publish(conn, ctx, source)
    Delivery.drain()

    {:ok, _} =
      call(
        conn,
        @guilds,
        "DeleteChannelFollow",
        %G.DeleteChannelFollowRequest{channel_id: ctx.feed, follow_id: f.follow_id},
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @messages,
        "EditMessage",
        %M.EditMessageRequest{
          channel_id: ctx.news,
          message_id: source.message_id,
          content: "после"
        },
        token: ctx.owner
      )

    Delivery.drain()
    assert [%M.Message{content: "до отписки"}] = copies(conn, ctx)

    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.news, message_ids: [source.message_id]},
        token: ctx.owner
      )

    Delivery.drain()
    assert [%M.Message{crosspost: %M.CrosspostInfo{source_deleted: true}}] = copies(conn, ctx)

    # Подписал читатель с правом в «Норе», потом новости от него закрыли — доставки нет.
    {:ok, %{role: role}} =
      call(
        conn,
        @guilds,
        "CreateRole",
        %G.CreateRoleRequest{
          guild_id: ctx.target_guild,
          name: "Вебхуки",
          permissions: 1 <<< 29
        },
        token: ctx.owner
      )

    {:ok, _} =
      call(
        conn,
        @guilds,
        "UpdateMember",
        %G.UpdateMemberRequest{
          guild_id: ctx.target_guild,
          user_id: ctx.reader_id,
          replace_roles: true,
          role_ids: [role.role_id]
        },
        token: ctx.owner
      )

    {:ok, _} = follow(conn, ctx, token: ctx.reader, target: ctx.other)

    {:ok, _} =
      call(
        conn,
        @guilds,
        "SetPermissionOverwrite",
        %G.SetPermissionOverwriteRequest{
          guild_id: ctx.source_guild,
          channel_id: ctx.news,
          overwrite: %G.PermissionOverwrite{
            target: :OVERWRITE_TARGET_MEMBER,
            target_id: ctx.reader_id,
            deny: 1 <<< 2
          }
        },
        token: ctx.owner
      )

    {:ok, _} = publish(conn, ctx, send!(conn, ctx, "закрытая новость"))
    Delivery.drain()
    assert copies(conn, ctx, ctx.other) == []
  end

  test "stats; deleting the news channel drops its follows", %{conn: conn} = ctx do
    {:ok, _} = follow(conn, ctx)
    {:ok, _} = follow(conn, ctx, target: ctx.other)

    {:ok, stats} =
      call(
        conn,
        @guilds,
        "GetChannelFollowerStats",
        %G.GetChannelFollowerStatsRequest{channel_id: ctx.news},
        token: ctx.reader
      )

    assert {stats.channel_count, stats.guild_count} == {2, 1}

    {:ok, _} =
      call(
        conn,
        @guilds,
        "DeleteChannel",
        %G.DeleteChannelRequest{guild_id: ctx.source_guild, channel_id: ctx.news},
        token: ctx.owner
      )

    assert Repo.aggregate(Follow, :count) == 0
  end

  test "a copy is rendered by Store for history readers", %{conn: conn} = ctx do
    {:ok, _} = follow(conn, ctx)
    source = send!(conn, ctx, "с превью")
    {:ok, message} = Store.fetch(ctx.news, source.message_id)
    {:ok, _} = publish(conn, ctx, source)

    image = %{"ns" => "kitsulan:guild:#{ctx.source_guild}", "blake3" => String.duplicate("c", 64)}

    Store.set_embeds!(
      message,
      [
        %{"url" => "https://example.org", "kind" => "link", "title" => "Пример", "image" => image}
      ],
      false
    )

    Delivery.drain()

    assert [%M.Message{embeds: [embed]}] = copies(conn, ctx)
    assert embed.title == "Пример"

    assert {"copy", "kitsulan:guild:#{ctx.target_guild}", String.duplicate("c", 64),
            "kitsulan:guild:#{ctx.source_guild}"} in Agent.get(:fake_news_node, & &1)
  end

  test "a report on a copy names the author of the source, as in Fluxer (R365)",
       %{conn: conn} = ctx do
    {:ok, _} = follow(conn, ctx)
    source = send!(conn, ctx, "новость")
    {:ok, _} = publish(conn, ctx, source)
    Delivery.drain()
    [copy] = copies(conn, ctx)

    report = fn reporter_id ->
      Reports.submit(
        reporter_id,
        {:message, %{channel_id: ctx.feed, message_id: copy.message_id}},
        Flows.revision(:message, nil),
        [%{screen_id: "root_message", option_id: "spam", item_ids: nil}],
        "ru"
      )
    end

    # Автор исходного на копию своего сообщения не жалуется.
    assert {:error, %{code: :invalid_argument}} = report.(ctx.owner_id)

    {:ok, %{id: id}} = report.(ctx.reader_id)
    filed = Repo.get!(Report, id)
    assert filed.reported_user_id == ctx.owner_id
    reported = Enum.find(filed.evidence["messages"], & &1["reported"])
    assert reported["author_id"] == ctx.owner_id

    assert {reported["crosspost"]["guild_name"], reported["crosspost"]["channel_name"]} ==
             {"Вести", "новости"}

    assert Map.has_key?(filed.evidence["users"], "#{ctx.owner_id}")
    assert filed.evidence["profile"]["id"] == ctx.owner_id

    # Панель называет источник копии.
    {:ok, _view, html} =
      conn
      |> Plug.Test.init_test_session(%{"admin_token" => ctx.owner})
      |> live(~p"/admin/reports/#{id}")

    assert html =~ "публикация из «Вести» · #новости"

    # Исходного больше нет — жаловаться на копию не на что.
    {:ok, _} =
      call(
        conn,
        @messages,
        "DeleteMessages",
        %M.DeleteMessagesRequest{channel_id: ctx.news, message_ids: [source.message_id]},
        token: ctx.owner
      )

    Delivery.drain()
    assert {:error, %{code: :not_found}} = report.(ctx.owner_id)
  end

  defp set_guild(conn, ctx, guild_id, fields) do
    request = struct(%G.UpdateGuildRequest{guild_id: guild_id}, fields)
    call(conn, @guilds, "UpdateGuild", request, token: ctx.owner)
  end

  defp set_channel(conn, ctx, guild_id, channel_id, fields) do
    request = struct(%G.UpdateChannelRequest{guild_id: guild_id, channel_id: channel_id}, fields)
    call(conn, @guilds, "UpdateChannel", request, token: ctx.owner)
  end

  test "community 18+ and content warnings: what may follow what, delivery, search (R364)",
       %{conn: conn} = ctx do
    # Всё сообщество-источник 18+: его новости — только в 18+, в том числе в канал сообщества 18+.
    {:ok, %{guild: %{nsfw: true}}} = set_guild(conn, ctx, ctx.source_guild, nsfw: true)
    assert :ERROR_REASON_FOLLOW_TARGET_NOT_ADULT = conn |> follow(ctx) |> reason()
    assert Kitsulan.Guilds.Mature.adult_channel?(ctx.news)
    refute Kitsulan.Guilds.Mature.adult_channel?(ctx.feed)

    {:ok, state} = Guilds.state(ctx.source_guild)
    assert [] = Kitsulan.Messages.Commands.searchable_channels(state, ctx.owner_id, false)
    assert ctx.news in Kitsulan.Messages.Commands.searchable_channels(state, ctx.owner_id, true)

    {:ok, _} = set_guild(conn, ctx, ctx.target_guild, nsfw: true)
    assert {:ok, _} = follow(conn, ctx)
    {:ok, _} = set_guild(conn, ctx, ctx.source_guild, nsfw: false)
    {:ok, _} = set_guild(conn, ctx, ctx.target_guild, nsfw: false)

    # Предупреждение у источника: только в канал с предупреждением — своим или сообщества — или 18+.
    assert {:ok, %{channel: %{content_warning: true, content_warning_text: "спойлеры"}}} =
             set_channel(conn, ctx, ctx.source_guild, ctx.news,
               content_warning: true,
               content_warning_text: "  спойлеры  "
             )

    assert :ERROR_REASON_FOLLOW_TARGET_NEEDS_WARNING =
             conn |> follow(ctx, target: ctx.other) |> reason()

    {:ok, %{guild: %{content_warning: true}}} =
      set_guild(conn, ctx, ctx.target_guild, content_warning: true)

    assert {:ok, _} = follow(conn, ctx, target: ctx.other)

    # Доставка сверяет правила заново: у сообщества-получателя предупреждение сняли — в «ленту» (без своего
    # предупреждения) копия не идёт, в 18+ «болталку» — идёт.
    {:ok, _} = set_guild(conn, ctx, ctx.target_guild, content_warning: false)
    {:ok, _} = set_channel(conn, ctx, ctx.target_guild, ctx.other, nsfw: true)
    {:ok, _} = publish(conn, ctx, send!(conn, ctx, "новость"))
    Delivery.drain()
    assert [] = copies(conn, ctx)
    assert [_] = copies(conn, ctx, ctx.other)

    # Текст — до 200 символов; у категории предупреждения нет.
    assert {:error, "invalid_argument", _, _} =
             set_guild(conn, ctx, ctx.source_guild,
               content_warning_text: String.duplicate("я", 201)
             )

    {:ok, %{channel: category}} =
      call(
        conn,
        @guilds,
        "CreateChannel",
        %G.CreateChannelRequest{
          guild_id: ctx.source_guild,
          kind: :CHANNEL_KIND_CATEGORY,
          name: "разное"
        },
        token: ctx.owner
      )

    assert {:error, "invalid_argument", _, _} =
             set_channel(conn, ctx, ctx.source_guild, category.channel_id, content_warning: true)

    # Смены — в журнале.
    log = %G.ListAuditLogRequest{guild_id: ctx.target_guild, action: :AUDIT_ACTION_GUILD_UPDATE}
    {:ok, %{entries: entries}} = call(conn, @guilds, "ListAuditLog", log, token: ctx.owner)
    keys = for entry <- entries, change <- entry.changes, uniq: true, do: change.key
    assert "nsfw" in keys and "content_warning" in keys
  end

  @tag media_filter: :normal
  test "публикация из открытого источника проходит фильтр получателя", ctx do
    {:ok, _} = follow(ctx.conn, ctx)

    assert {:ok, _} =
             call(
               ctx.conn,
               "kitsulan.guild.v1.GuildService",
               "UpdateGuild",
               %G.UpdateGuildRequest{guild_id: ctx.target_guild, explicit_content_filter: 1},
               token: ctx.owner
             )

    source = send!(ctx.conn, ctx, "News", files: [String.duplicate("a", 64)])
    assert [%{media_check: ""}] = source.attachments
    {:ok, _} = publish(ctx.conn, ctx, source)
    assert Delivery.drain() == 1

    assert [%{attachments: [%{media_check: "unverified", sensitive: true}]}] =
             copies(ctx.conn, ctx)
  end
end
