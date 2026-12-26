defmodule KitsulanWeb.BotAPITest do
  use KitsulanWeb.ConnCase, async: false
  import KitsulanWeb.{GatewayHelpers, RpcHelpers}
  alias Kitsulan.{Bots, DeveloperApplications}
  alias Kitsulan.Identity.V1, as: I
  alias Kitsulan.Message.V1, as: M
  setup_all :start_gateway
  setup [:put_client_ip, :reset_runtime, :gateway_world]

  setup ctx do
    :ets.delete_all_objects(Kitsulan.RateLimit)
    {:ok, app} = DeveloperApplications.create(ctx.owner_id, "Test bot")

    {:ok, token} =
      Bots.manage(ctx.owner_id, %I.ManageApplicationBotRequest{
        action: :BOT_ACTION_CREATE,
        application_id: app.id,
        request_send: true,
        request_history: true
      })

    {:ok, bot} = Bots.authenticate(token)

    request = %I.InstallGuildBotRequest{
      guild_id: ctx.guild_id,
      application_id: app.id,
      bot_id: bot,
      send: true
    }

    %{token: token, bot: bot, request: request, path: "/api/v10/channels/#{ctx.public}/messages"}
  end

  defp grant(c, opts) do
    assert {:ok, :ok} = Bots.guild(c.owner_id, :install, struct(c.request, opts))
  end

  defp req(c, method, path, body \\ %{}) do
    build_conn()
    |> put_req_header("authorization", "Bot " <> c.token)
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, method, path, Jason.encode!(body))
  end

  test "сессия пользователя не заменяет токен, каналы ограничены установкой и @everyone", c do
    assert req(%{c | token: c.owner}, :get, "/api/v1/users/@me").status == 401
    assert %{"id" => id, "bot" => true} = json_response(req(c, :get, "/api/v10/users/@me"), 200)
    assert id == to_string(c.bot)
    path = "/api/v1/guilds/#{c.guild_id}/channels"
    assert req(c, :get, path).status == 403
    grant(c, [])
    assert [%{"id" => channel}] = json_response(req(c, :get, path), 200)
    assert channel == to_string(c.public)
    assert req(c, :get, "/api/v1/channels/#{c.secret}").status == 404

    assert req(c, :post, "/api/v10/channels/#{c.secret}/messages", %{content: "hidden"}).status ==
             404

    assert {:ok, :ok} = Bots.guild(c.owner_id, :remove, c.request)
    assert req(c, :get, path).status == 403

    assert {:ok, _} =
             Bots.manage(c.owner_id, %I.ManageApplicationBotRequest{
               application_id: c.request.application_id,
               action: :BOT_ACTION_REVOKE
             })

    assert req(c, :get, "/api/v1/users/@me").status == 401
  end

  test "отправка без истории, изменение и удаление своих, пагинация и поиск", c do
    grant(c, [])
    say(c.conn, c.user, c.public, "human")

    assert %{"id" => id, "author" => %{"bot" => true}, "mention_everyone" => false} =
             json_response(req(c, :post, c.path, %{content: "@everyone build"}), 200)

    item = c.path <> "/" <> id
    assert req(c, :get, c.path).status == 403
    assert req(c, :get, item).status == 403

    assert %{"content" => "build fixed"} =
             json_response(req(c, :patch, item, %{content: "build fixed"}), 200)

    grant(c, history: true)
    assert %{"id" => ^id} = json_response(req(c, :get, item), 200)
    assert [%{"id" => ^id}, %{"id" => other}] = json_response(req(c, :get, c.path), 200)
    assert [%{"id" => ^other}] = json_response(req(c, :get, c.path <> "?before=" <> id), 200)

    assert [%{"id" => ^id}] =
             json_response(req(c, :get, c.path <> "?after=" <> other <> "&limit=1"), 200)

    assert req(c, :delete, c.path <> "/" <> other).status == 404
    assert req(c, :patch, c.path <> "/" <> other, %{content: "no"}).status == 404

    for {kind, content} <- [
          {:SEARCH_AUTHOR_TYPE_BOT, "build fixed"},
          {:SEARCH_AUTHOR_TYPE_USER, "human"}
        ] do
      r = %M.SearchMessagesRequest{
        scope: :SEARCH_SCOPE_GUILD,
        guild_id: c.guild_id,
        author_types: [kind]
      }

      assert {:ok, %{messages: [%{content: ^content}]}} =
               call(c.conn, "kitsulan.message.v1.MessageService", "SearchMessages", r,
                 token: c.user
               )
    end

    assert req(c, :delete, item).status == 204
    assert req(c, :get, item).status == 404
  end

  test "запрет отправки и проверка входа", c do
    grant(c, history: true, send: false)
    assert req(c, :post, c.path, %{content: "no"}).status == 403
    assert req(c, :get, c.path <> "?limit=101").status == 400
    assert req(c, :get, c.path <> "?after=1&before=2").status == 400
    assert req(c, :get, c.path <> "/18446744073709551615").status == 400
    grant(c, [])
    assert req(c, :post, c.path, %{content: "bad", embeds: [%{}]}).status == 400
    assert req(c, :post, c.path, %{content: "bad", attachments: [%{}]}).status == 400
    assert req(c, :post, c.path, %{content: " "}).status == 400
  end

  defp upload(c, method, path, payload, bytes, name) do
    body =
      "--kit\r\nContent-Disposition: form-data; name=\"payload_json\"\r\n\r\n" <>
        Jason.encode!(payload) <>
        "\r\n--kit\r\nContent-Disposition: form-data; name=\"files[0]\"; filename=\"#{name}\"\r\nContent-Type: image/png\r\n\r\n" <>
        bytes <> "\r\n--kit--\r\n"

    build_conn()
    |> put_req_header("authorization", "Bot " <> c.token)
    |> put_req_header("content-type", "multipart/form-data; boundary=kit")
    |> dispatch(@endpoint, method, path, body)
  end

  test "multipart: повтор, сохранение, добавление и удаление файлов бота", c do
    KitsulanWeb.TestMedia.node_for_media()
    grant(c, use_role: true)
    data = %{nonce: "files", enforce_nonce: true, attachments: [%{id: "0", description: "first"}]}
    bytes = :binary.copy("a", 350_000)
    first = json_response(upload(c, :post, c.path, data, bytes, "one.png"), 200)

    assert %{
             "id" => mid,
             "attachments" => [
               %{"id" => aid, "description" => "first", "filename" => "one.png"} = file
             ]
           } = first

    refute Map.has_key?(file, "blake3")
    assert file["url"] == "" and file["proxy_url"] == ""

    assert [[true, true]] =
             Kitsulan.Repo.query!(
               "SELECT has_file,has_image FROM messages WHERE channel_id=$1 AND id=$2",
               [c.public, String.to_integer(mid)]
             ).rows

    assert json_response(upload(c, :post, c.path, data, bytes, "one.png"), 200) == first
    assert upload(c, :post, c.path, data, "other", "one.png").status == 400
    item = c.path <> "/" <> mid

    assert %{"attachments" => [^file]} =
             json_response(req(c, :patch, item, %{content: "caption"}), 200)

    assert upload(
             c,
             :patch,
             item,
             %{content: "bad", attachments: [%{id: "999999"}]},
             "x",
             "two.png"
           ).status == 400

    assert %{"content" => "caption", "attachments" => [^file]} =
             json_response(req(c, :get, item), 200)

    add = %{attachments: [%{id: aid}, %{id: 0}]}

    assert %{"attachments" => [^file, %{"id" => second, "filename" => "two.png"} = two]} =
             json_response(upload(c, :patch, item, add, "two", "two.png"), 200)

    assert %{"attachments" => [^two]} =
             json_response(req(c, :patch, item, %{attachments: [%{id: second}]}), 200)

    assert %{"attachments" => []} = json_response(req(c, :patch, item, %{attachments: []}), 200)
    assert %{"attachments" => []} = json_response(req(c, :get, item), 200)

    assert [[false, false]] =
             Kitsulan.Repo.query!(
               "SELECT has_file,has_image FROM messages WHERE channel_id=$1 AND id=$2",
               [c.public, String.to_integer(mid)]
             ).rows

    # Повтор, конфликт nonce, неверный ID и два удалённых файла.
    assert [[5]] = Kitsulan.Repo.query!("SELECT count(*) FROM file_releases").rows
  end

  test "multipart требует роль и право прикреплять файлы в родителе ветки", c do
    KitsulanWeb.TestMedia.node_for_media()
    grant(c, history: true)
    assert upload(c, :post, c.path, %{}, "test", "a.png").status == 403
    grant(c, use_role: true)
    id = thread(c, c.public)
    path = "/api/v10/channels/#{id}/messages"
    overwrite(c, c.public, role(c), [], [:attach_files])
    assert upload(c, :post, path, %{}, "test", "a.png").status == 403
    overwrite(c, c.public, role(c), [:attach_files], [])
    assert %{"id" => mid} = json_response(upload(c, :post, path, %{}, "test", "a.png"), 200)
    patch_thread(c, id, locked: true)
    assert upload(c, :patch, path <> "/" <> mid, %{}, "test", "b.png").status == 403
  end

  defp reserve(c, cid, size) do
    path = "/api/v10/channels/#{cid}/attachments"
    first = %{id: "0", filename: "draft.txt", file_size: size, content_type: "text/plain"}

    %{
      "attachments" => [
        %{"upload_url" => url, "upload_filename" => key, "upload_mode" => "singlepart"}
      ]
    } = json_response(req(c, :post, path, %{attachments: [first]}), 200)

    {URI.parse(url).path, %{id: 0, filename: "draft.txt", upload_filename: key}}
  end

  defp put_file(path, data) do
    build_conn()
    |> put_req_header("content-type", "application/octet-stream")
    |> put(path, data)
    |> Map.fetch!(:status)
  end

  @part 10 * 1024 * 1024
  defp parts(c) do
    path = "/api/v10/channels/#{c.public}/attachments"
    file = %{id: "0", filename: "parts.bin", file_size: @part + 3}

    assert %{
             "attachments" => [
               %{
                 "upload_mode" => "multipart",
                 "upload_filename" => name,
                 "upload_id" => id,
                 "part_size" => @part,
                 "parts" => [
                   %{"part_number" => 1, "upload_url" => a},
                   %{"part_number" => 2, "upload_url" => b}
                 ]
               }
             ]
           } = json_response(req(c, :post, path, %{attachments: [file]}), 200)

    {path, URI.parse(a).path, URI.parse(b).path,
     %{uploads: [%{upload_id: id, upload_filename: name}]},
     %{attachments: [Map.put(file, :upload_filename, name)]}}
  end

  if System.get_env("KL_BOT_KITSUNEBI_IMAGE") do
    @tag timeout: 120_000
    test "Kitsunebi: параллельные PUT через HTTP и сверка собранного файла", c do
      alias Kitsulan.Files

      {id, 0} =
        System.cmd("docker", [
          "run",
          "--rm",
          "--pull=never",
          "-d",
          "-p",
          "127.0.0.1::4200",
          "-e",
          "KITSUNEBI_TRUSTED_ISSUERS=" <> Files.issuer(),
          System.fetch_env!("KL_BOT_KITSUNEBI_IMAGE")
        ])

      id = String.trim(id)
      old = Application.get_env(:kitsulan, :files_url)

      on_exit(fn ->
        Application.put_env(:kitsulan, :files_url, old)
        System.cmd("docker", ["stop", id])
      end)

      {address, 0} = System.cmd("docker", ["port", id, "4200/tcp"])
      base = "http://" <> String.trim(address)
      Application.put_env(:kitsulan, :files_url, base)

      assert Enum.any?(1..60, fn _ ->
               Process.sleep(250)
               Files.ready(500) == :ok
             end)

      grant(c, use_role: true)
      {path, a, b, batch, post} = parts(c)
      data = :crypto.strong_rand_bytes(@part)

      tasks =
        for {url, bytes} <- [{b, "end"}, {a, data}] do
          Task.async(fn ->
            {:ok, response} =
              Req.put("http://127.0.0.1:#{c.port}" <> url,
                body: bytes,
                retry: false,
                receive_timeout: 30_000
              )

            response.status
          end)
        end

      assert Task.await_many(tasks, 40_000) == [200, 200]
      assert put_file(b, "end") == 200
      assert req(c, :post, path <> "/complete", batch).status == 200
      assert %{"id" => mid} = json_response(req(c, :post, c.path, post), 200)
      {:ok, m} = Kitsulan.Messages.Store.fetch(c.public, String.to_integer(mid))
      [file] = m.attachments
      ns = file["ns"]
      hex = file["blake3"]
      {:ok, passport} = Files.scan_passport(ns, hex)

      {:ok, %{status: 200, body: actual}} =
        Req.get(base <> "/v1/ns/" <> ns <> "/blob/" <> hex,
          headers: [{"authorization", "Bearer " <> passport}],
          decode_body: false,
          retry: false
        )

      assert :crypto.hash(:sha256, actual) == :crypto.hash(:sha256, [data, "end"])
    end
  end

  test "части в обратном порядке, повтор, сборка, публикация и проверка байтов", c do
    KitsulanWeb.TestMedia.node_for_media()
    grant(c, use_role: true)
    assert Kitsulan.BotUploadParts.part_size(@part) == nil
    assert Kitsulan.BotUploadParts.part_size(201 * 1024 * 1024) == 11 * 1024 * 1024
    {path, a, b, batch, post} = parts(c)
    done = path <> "/complete"
    assert put_file(Path.join(Path.dirname(b), hd(batch.uploads).upload_id), "end") == 404
    assert put_file(b, "ab") == 400
    assert put_file(b, "end") == 200
    assert put_file(b, "end") == 200
    assert put_file(b, "bad") == 400
    assert req(c, :post, done, batch).status == 400
    assert req(c, :post, c.path, post).status == 400
    data = :binary.copy("a", @part)
    assert put_file(a, data) == 200
    name = hd(batch.uploads).upload_filename

    assert %{"uploads" => [%{"upload_filename" => ^name}]} =
             json_response(req(c, :post, done, batch), 200)

    assert req(c, :post, done, batch).status == 200
    assert put_file(b, "end") == 404
    assert req(c, :post, path <> "/abort", batch).status == 400

    assert %{"attachments" => [%{"filename" => "parts.bin"}]} =
             json_response(req(c, :post, c.path, post), 200)

    expected = data <> "end"

    key =
      {"kitsulan:guild:#{c.guild_id}",
       Base.encode16(:crypto.hash(:sha256, expected), case: :lower)}

    assert [{_, ^expected}] = :ets.lookup(:test_media_objects, key)
  end

  test "отмена, привязка частей к каналу, разрешения и срок", c do
    KitsulanWeb.TestMedia.node_for_media()
    grant(c, use_role: true)
    {path, a, b, batch, _} = parts(c)
    assert put_file(b, "end") == 200
    tid = thread(c, c.public)
    assert req(c, :post, "/api/v10/channels/#{tid}/attachments/abort", batch).status == 400
    overwrite(c, c.public, role(c), [], [:attach_files])
    assert put_file(b, "end") == 404
    assert req(c, :post, path <> "/complete", batch).status == 403
    overwrite(c, c.public, role(c), [:attach_files], [])
    assert req(c, :post, path <> "/abort", batch).status == 204
    assert put_file(a, "x") == 404
    assert put_file(b, "end") == 404
    {_, _, b, _, _} = parts(c)
    Kitsulan.Repo.query!("UPDATE bot_uploads SET expires_at=now()-interval '1 second'")
    assert put_file(b, "end") == 404
    assert Kitsulan.BotUploads.sweep() == 1
    assert [[0]] = Kitsulan.Repo.query!("SELECT count(*) FROM bot_upload_parts").rows
  end

  test "после ошибки чтения можно завершить без повторной передачи частей", c do
    KitsulanWeb.TestMedia.node_for_media()
    grant(c, use_role: true)
    {path, a, b, batch, _} = parts(c)
    assert put_file(a, :binary.copy("x", @part)) == 200
    assert put_file(b, "end") == 200

    key =
      {"kitsulan:bot-parts:#{c.guild_id}",
       Base.encode16(:crypto.hash(:sha256, "end"), case: :lower)}

    :ets.insert(:test_media_objects, {key, "bad"})
    assert req(c, :post, path <> "/complete", batch).status == 503
    :ets.insert(:test_media_objects, {key, "end"})
    assert req(c, :post, path <> "/complete", batch).status == 200
  end

  test "загрузка до отправки, границы размера, одноразовая публикация, повтор и правка", c do
    KitsulanWeb.TestMedia.node_for_media()
    grant(c, use_role: true)
    {url, ref} = reserve(c, c.public, 3)
    input = %{attachments: [ref], enforce_nonce: true, nonce: "staged"}
    assert req(c, :post, c.path, input).status == 400
    assert put_file(url, "ab") == 400
    assert put_file(url, "abcd") == 413
    assert put_file(url, "abc") == 200
    assert put_file(url, "abc") == 404
    assert req(c, :post, c.path, %{attachments: [%{ref | filename: "bad"}]}).status == 400
    first = json_response(req(c, :post, c.path, input), 200)
    assert %{"id" => mid, "attachments" => [%{"filename" => "draft.txt"}]} = first
    assert json_response(req(c, :post, c.path, input), 200) == first
    assert req(c, :post, c.path, %{input | nonce: "second"}).status == 400
    Kitsulan.Repo.query!("UPDATE bot_uploads SET expires_at=now()-interval '1 second'")
    assert Kitsulan.BotUploads.sweep() == 1
    assert json_response(req(c, :post, c.path, input), 200) == first
    item = c.path <> "/" <> mid
    {next, key} = reserve(c, c.public, 3)
    assert put_file(next, "xyz") == 200

    assert %{"content" => "edited"} =
             json_response(req(c, :patch, item, %{content: "edited", attachments: [key]}), 200)

    assert req(c, :patch, item, %{content: "bad", attachments: [key]}).status == 400
    assert %{"content" => "edited"} = json_response(req(c, :get, item), 200)
  end

  test "предварительная загрузка привязана к ветке, токену и праву прикреплять", c do
    KitsulanWeb.TestMedia.node_for_media()
    grant(c, use_role: true)
    tid = thread(c, c.public)
    {url, ref} = reserve(c, tid, 3)
    {other, _} = reserve(c, tid, 3)
    path = "/api/v10/channels/#{tid}/messages"
    assert put_file(url, "abc") == 200
    input = %{attachments: [ref]}
    assert req(c, :post, c.path, input).status == 400
    overwrite(c, c.public, role(c), [], [:attach_files])
    assert req(c, :post, path, input).status == 403
    assert put_file(other, "abc") == 404
    overwrite(c, c.public, role(c), [:attach_files], [])

    {:ok, new} =
      Bots.manage(c.owner_id, %I.ManageApplicationBotRequest{
        application_id: c.request.application_id,
        action: :BOT_ACTION_ROTATE
      })

    assert req(%{c | token: new}, :post, path, input).status == 400
    assert put_file(other, "abc") == 404
  end

  test "ключ другого бота не принимается, неудачная публикация не тратит свой ключ", c do
    KitsulanWeb.TestMedia.node_for_media()
    grant(c, use_role: true)
    {:ok, app} = DeveloperApplications.create(c.owner_id, "Other uploader")

    {:ok, token} =
      Bots.manage(c.owner_id, %I.ManageApplicationBotRequest{
        action: :BOT_ACTION_CREATE,
        application_id: app.id
      })

    {:ok, other} = Bots.authenticate(token)

    {:ok, :ok} =
      Bots.guild(c.owner_id, :install, %I.InstallGuildBotRequest{
        application_id: app.id,
        bot_id: other,
        guild_id: c.guild_id,
        use_role: true
      })

    {url, ref} = reserve(c, c.public, 3)
    assert put_file(url, "abc") == 200
    input = %{attachments: [ref]}
    assert req(%{c | token: token}, :post, c.path, input).status == 400
    assert req(c, :post, c.path, %{attachments: [Map.put(ref, :file_size, 7)]}).status == 400

    assert req(c, :post, c.path, Map.put(input, :content, String.duplicate("x", 4001))).status ==
             400

    assert req(c, :post, c.path, input).status == 200
    assert req(c, :post, c.path, input).status == 400
  end

  test "истечение и удаление установки закрывают загрузку", c do
    grant(c, use_role: true)
    {url, _} = reserve(c, c.public, 1)
    Kitsulan.Repo.query!("UPDATE bot_uploads SET expires_at=now()-interval '1 second'")
    assert put_file(url, "a") == 404
    assert Kitsulan.BotUploads.sweep() == 1
    {url, _} = reserve(c, c.public, 1)
    assert {:ok, :ok} = Bots.guild(c.owner_id, :remove, c.request)
    assert put_file(url, "a") == 404
  end

  test "5.2.6: вложение при правке не меняет текст даже частично", c do
    grant(c, history: true)
    %{"id" => id} = json_response(req(c, :post, c.path, %{content: "original"}), 200)
    item = c.path <> "/" <> id
    file = %{id: "0", filename: "note.txt", upload_filename: "pending/note.txt"}

    assert req(c, :patch, item, %{content: "changed", attachments: [file]}).status == 400

    assert %{"content" => "original", "edited_timestamp" => nil} =
             json_response(req(c, :get, item), 200)
  end

  defp bot_privacy(c, ids, default \\ false) do
    req = %Kitsulan.Settings.V1.SetUserSettingsRequest{
      bot_default_guilds_restricted: default,
      bot_restricted_guilds: %Kitsulan.Settings.V1.RestrictedGuilds{guild_ids: ids}
    }

    assert {:ok, _} =
             call(c.conn, "kitsulan.settings.v1.SettingsService", "SetUserSettings", req,
               token: c.user
             )
  end

  test "ЛС бота: отдельное согласие, текст, история пары и отзыв", c do
    open = "/api/v10/users/@me/channels"
    recipient = %{recipient_id: to_string(c.user_id)}
    assert req(c, :post, open, recipient).status == 404
    grant(c, [])

    assert {:ok, _} =
             call(
               c.conn,
               "kitsulan.guild.v1.GuildService",
               "UpdateGuild",
               %Kitsulan.Guild.V1.UpdateGuildRequest{
                 guild_id: c.guild_id,
                 member_dms_disabled: true
               },
               token: c.owner
             )

    refute Kitsulan.Direct.deliverable?(c.user_id, c.owner_id)

    assert %{"id" => id, "type" => 1, "recipients" => [%{"bot" => false}]} =
             json_response(req(c, :post, open, recipient), 200)

    cid = String.to_integer(id)
    assert %{"id" => ^id} = json_response(req(c, :post, open, recipient), 200)
    assert Kitsulan.Direct.list(c.user_id) |> Enum.all?(&(&1.participant.channel_id != cid))
    path = "/api/v10/channels/" <> id
    assert %{"type" => 1} = json_response(req(c, :get, path), 200)
    messages = path <> "/messages"
    body = %{content: "hello", nonce: "dm", enforce_nonce: true}
    assert %{"id" => mid} = json_response(req(c, :post, messages, body), 200)
    assert %{"id" => ^mid} = json_response(req(c, :post, messages, body), 200)
    item = messages <> "/" <> mid

    assert %{"content" => "edited"} =
             json_response(req(c, :patch, item, %{content: "edited"}), 200)

    say(c.conn, c.user, cid, "answer")

    assert [%{"content" => "answer", "id" => other}, %{"content" => "edited"}] =
             json_response(req(c, :get, messages), 200)

    assert req(c, :delete, messages <> "/" <> other).status == 403

    assert req(c, :post, path <> "/attachments", %{
             attachments: [%{id: "0", filename: "x", file_size: 1}]
           }).status == 404

    assert {:error, %{code: :permission_denied}} =
             Kitsulan.Messages.authorize(0, c.user_id, cid, [:attach_files])

    refute Kitsulan.Direct.Privacy.can_call?(c.user_id, c.bot)
    refute Kitsulan.Direct.Privacy.can_add_to_group?(c.user_id, c.bot)
    bot_privacy(c, [c.guild_id])
    assert req(c, :get, item).status == 404
    assert req(c, :post, messages, %{content: "no"}).status == 404
    assert req(c, :post, open, recipient).status == 404
    assert {:ok, %{can_send: false}} = Kitsulan.Direct.open(c.user_id, c.bot)

    assert {:error, _} =
             Kitsulan.Messages.send_message(0, c.user_id, cid, %{
               content: "no",
               nonce: 1,
               reply_to_id: nil
             })

    bot_privacy(c, [])
    assert req(c, :get, item).status == 200
    assert req(c, :delete, item).status == 204
    assert {:ok, :ok} = Bots.guild(c.owner_id, :remove, c.request)
    assert req(c, :get, messages).status == 404
    assert {:ok, %{can_send: false}} = Kitsulan.Direct.open(c.user_id, c.bot)

    assert {:ok, %{messages: [%{content: "answer"}]}} =
             Kitsulan.Messages.history(0, c.user_id, cid, nil, 20)
  end

  test "ЛС ботов: новые сообщества, повторное вступление, блокировка, последняя установка", c do
    grant(c, [])
    bot_privacy(c, [c.guild_id], true)

    assert {:ok, g} =
             Kitsulan.Guilds.create_guild(c.owner_id, %{
               name: "second",
               icon_blake3: nil,
               initial_channels: []
             })

    grant(c, guild_id: g.id)
    assert {:ok, %{code: code}} = Kitsulan.Guilds.create_invite(g.id, c.owner_id, 0, 0, 0)
    assert {:ok, _} = Kitsulan.Guilds.join_by_invite(c.user_id, code)
    refute Kitsulan.Direct.deliverable?(c.user_id, c.bot)
    {phone, ready, _} = sync(c.port, c.user)
    assert ready.user_settings.bot_default_guilds_restricted

    assert Enum.sort(ready.user_settings.bot_restricted_guilds.guild_ids) ==
             Enum.sort([g.id, c.guild_id])

    KitsulanWeb.GatewayClient.close(phone)
    bot_privacy(c, [c.guild_id, g.id])
    assert {:ok, true} = Kitsulan.Guilds.leave_guild(g.id, c.user_id, 0)
    assert {:ok, _} = Kitsulan.Guilds.join_by_invite(c.user_id, code)
    assert {:ok, %{can_send: true}} = Kitsulan.Direct.open(c.user_id, c.bot)

    for blocked <- [true, false] do
      assert {:ok, _} =
               call(
                 c.conn,
                 "kitsulan.relationship.v1.RelationshipService",
                 "SetBlocked",
                 %Kitsulan.Relationship.V1.SetBlockedRequest{user_id: c.bot, blocked: blocked},
                 token: c.user
               )

      assert Kitsulan.Direct.deliverable?(c.bot, c.user_id) == not blocked
    end

    assert {:ok, true} = Kitsulan.Guilds.leave_guild(g.id, c.user_id, 0)
    refute Kitsulan.Direct.deliverable?(c.bot, c.user_id)
  end

  test "3.1.6: чужие ЛС недоступны, правила обычных ЛС не влияют на ботов", c do
    grant(c, history: true)

    {:ok, %{channel: dm}} =
      call(
        c.conn,
        "kitsulan.direct.v1.DirectService",
        "OpenDirectChannel",
        %Kitsulan.Direct.V1.OpenDirectChannelRequest{user_id: c.user_id},
        token: c.owner
      )

    {:ok, %{thread: thread}} =
      call(
        c.conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %Kitsulan.Thread.V1.CreateThreadRequest{channel_id: c.public, name: "test"},
        token: c.owner
      )

    for channel <- [dm.channel_id, thread.thread_id] do
      path = "/api/v10/channels/#{channel}"
      assert req(c, :get, path).status == 404
      assert req(c, :get, path <> "/messages").status == 404
      assert req(c, :post, path <> "/messages", %{content: "no"}).status == 404
    end

    for ids <- [[], [c.guild_id]] do
      settings = %Kitsulan.Settings.V1.SetUserSettingsRequest{
        restricted_guilds: %Kitsulan.Settings.V1.RestrictedGuilds{guild_ids: ids}
      }

      assert {:ok, _} =
               call(c.conn, "kitsulan.settings.v1.SettingsService", "SetUserSettings", settings,
                 token: c.user
               )

      assert %{"type" => 1} =
               json_response(
                 req(c, :post, "/api/v10/users/@me/channels", %{
                   recipient_id: to_string(c.user_id)
                 }),
                 200
               )
    end
  end

  test "сообщение доходит до участника, изменения прав канала сразу ограничивают бота", c do
    grant(c, history: true)
    {client, _, _} = sync(c.port, c.user)
    assert req(c, :post, c.path, %{content: "event"}).status == 200
    {client, %{kind: {:event, %{kind: {:message_created, event}}}}} = next_event(client)
    assert event.message.author_id == c.bot
    assert event.message.content == "event"
    KitsulanWeb.GatewayClient.close(client)

    alias Kitsulan.Guild.V1, as: G

    hide = %G.SetPermissionOverwriteRequest{
      guild_id: c.guild_id,
      channel_id: c.public,
      overwrite: %G.PermissionOverwrite{
        target: :OVERWRITE_TARGET_ROLE,
        target_id: c.guild_id,
        deny: Kitsulan.Guilds.Permissions.mask([:read_history, :send_messages])
      }
    }

    assert {:ok, _} =
             call(c.conn, "kitsulan.guild.v1.GuildService", "SetPermissionOverwrite", hide,
               token: c.owner
             )

    assert req(c, :get, "/api/v10/channels/#{c.public}").status == 200
    assert req(c, :get, c.path).status == 403
    assert req(c, :post, c.path, %{content: "no"}).status == 403
  end

  test "при замене перестаёт действовать старый токен, новый наследует только текущие права", c do
    grant(c, history: true)

    {:ok, new} =
      Bots.manage(c.owner_id, %I.ManageApplicationBotRequest{
        application_id: c.request.application_id,
        action: :BOT_ACTION_ROTATE
      })

    assert req(c, :get, c.path).status == 401
    assert req(%{c | token: new}, :get, c.path).status == 200
    grant(c, history: false)
    assert req(%{c | token: new}, :get, c.path).status == 403
  end

  alias Kitsulan.Guild.V1, as: G
  alias Kitsulan.Thread.V1, as: T
  alias Kitsulan.Guilds.Permissions

  defp guild(c, action, request),
    do: call(c.conn, "kitsulan.guild.v1.GuildService", action, request, token: c.owner)

  defp thread(c, channel, kind \\ :THREAD_KIND_PUBLIC) do
    {:ok, %{thread: th}} =
      call(
        c.conn,
        "kitsulan.thread.v1.ThreadService",
        "CreateThread",
        %T.CreateThreadRequest{channel_id: channel, name: "thread", kind: kind},
        token: c.owner
      )

    th.thread_id
  end

  defp patch_thread(c, id, opts) do
    assert {:ok, _} =
             call(
               c.conn,
               "kitsulan.thread.v1.ThreadService",
               "UpdateThread",
               struct!(%T.UpdateThreadRequest{thread_id: id}, opts),
               token: c.owner
             )
  end

  defp role(c) do
    {:ok, [%{role_id: id}]} = Bots.guild(c.owner_id, :list, c.request)
    id
  end

  defp overwrite(c, channel, id, allow, deny) do
    assert {:ok, _} =
             guild(c, "SetPermissionOverwrite", %G.SetPermissionOverwriteRequest{
               guild_id: c.guild_id,
               channel_id: channel,
               overwrite: %G.PermissionOverwrite{
                 target: :OVERWRITE_TARGET_ROLE,
                 target_id: id,
                 allow: Permissions.mask(allow),
                 deny: Permissions.mask(deny)
               }
             })
  end

  test "для управления нужны оба права и роль выше бота, закрытый канал нельзя открыть без доступа",
       c do
    request = %{c.request | use_role: true}

    {:ok, %{role: manager}} =
      guild(c, "CreateRole", %G.CreateRoleRequest{
        guild_id: c.guild_id,
        name: "manager",
        permissions: Permissions.mask([:manage_guild])
      })

    {:ok, _} =
      guild(c, "UpdateMember", %G.UpdateMemberRequest{
        guild_id: c.guild_id,
        user_id: c.user_id,
        replace_roles: true,
        role_ids: [manager.role_id]
      })

    assert {:error, %{code: :permission_denied}} = Bots.guild(c.user_id, :install, request)

    set = fn rights ->
      {:ok, _} =
        guild(c, "UpdateRole", %G.UpdateRoleRequest{
          guild_id: c.guild_id,
          role_id: manager.role_id,
          permissions: Permissions.mask(rights)
        })
    end

    set.([:manage_roles])
    assert {:error, %{code: :permission_denied}} = Bots.guild(c.user_id, :install, request)
    set.([:manage_roles, :manage_guild])
    assert {:ok, :ok} = Bots.guild(c.user_id, :install, request)
    id = role(c)

    assert {:error, "permission_denied", _, _} =
             guild(
               %{c | owner: c.user},
               "SetPermissionOverwrite",
               %G.SetPermissionOverwriteRequest{
                 guild_id: c.guild_id,
                 channel_id: c.secret,
                 overwrite: %G.PermissionOverwrite{
                   target: :OVERWRITE_TARGET_ROLE,
                   target_id: id,
                   allow: Permissions.mask([:view_channel])
                 }
               }
             )

    {:ok, _} =
      guild(c, "ReorderRoles", %G.ReorderRolesRequest{
        guild_id: c.guild_id,
        role_ids: [manager.role_id, id]
      })

    assert {:error, %{code: :permission_denied}} = Bots.guild(c.user_id, :install, request)
    assert {:error, %{code: :permission_denied}} = Bots.guild(c.user_id, :remove, request)
    assert role(c) == id
  end

  test "роль наследует @everyone, открывает скрытый канал, не выдаётся людям и удаляется вместе с установкой",
       c do
    grant(c, use_role: true, send: false)
    id = role(c)
    assert id > 0
    assert req(c, :get, c.path).status == 200
    assert req(c, :post, c.path, %{content: "everyone"}).status == 200

    assert {:error, "invalid_argument", _, _} =
             guild(c, "UpdateMember", %G.UpdateMemberRequest{
               guild_id: c.guild_id,
               user_id: c.user_id,
               replace_roles: true,
               role_ids: [id]
             })

    assert {:error, "invalid_argument", _, _} =
             guild(c, "UpdateRole", %G.UpdateRoleRequest{
               guild_id: c.guild_id,
               role_id: id,
               name: "bad"
             })

    assert {:error, "invalid_argument", _, _} =
             guild(c, "DeleteRole", %G.DeleteRoleRequest{guild_id: c.guild_id, role_id: id})

    secret = "/api/v10/channels/#{c.secret}/messages"
    assert req(c, :get, secret).status == 404
    overwrite(c, c.secret, id, [:view_channel], [:send_messages])
    assert req(c, :get, secret).status == 200
    assert req(c, :post, secret, %{content: "no"}).status == 403
    grant(c, use_role: true, history: true)
    assert role(c) == id
    assert {:error, _} = Bots.guild(c.owner_id, :install, c.request)
    assert {:ok, :ok} = Bots.guild(c.owner_id, :remove, c.request)
    assert is_nil(Kitsulan.Repo.get(Kitsulan.Guilds.Role, id))
    grant(c, use_role: true)
    assert role(c) != id
    assert req(c, :get, secret).status == 404
    other = role(c)
    assert {:ok, _} = DeveloperApplications.delete(c.owner_id, c.request.application_id)
    refute Kitsulan.Repo.get(Kitsulan.Guilds.Role, other)

    {:ok, %{entries: entries}} =
      guild(c, "ListAuditLog", %G.ListAuditLogRequest{guild_id: c.guild_id})

    actions =
      for e <- entries,
          e.target_id in [id, other] and
            e.action in [
              :AUDIT_ACTION_ROLE_CREATE,
              :AUDIT_ACTION_ROLE_UPDATE,
              :AUDIT_ACTION_ROLE_DELETE
            ],
          do: {e.target_id, e.action, e.actor_id}

    assert actions == [
             {other, :AUDIT_ACTION_ROLE_DELETE, 0},
             {other, :AUDIT_ACTION_ROLE_CREATE, c.owner_id},
             {id, :AUDIT_ACTION_ROLE_DELETE, c.owner_id},
             {id, :AUDIT_ACTION_ROLE_UPDATE, c.owner_id},
             {id, :AUDIT_ACTION_ROLE_CREATE, c.owner_id}
           ]
  end

  test "публичные ветки, приватность, переопределения, запрет записи в архиве и под замком", c do
    grant(c, use_role: true)
    id = thread(c, c.public)
    private = thread(c, c.public, :THREAD_KIND_PRIVATE)
    hidden = thread(c, c.secret)
    path = "/api/v10/channels/#{id}"
    list = "/api/v1/guilds/#{c.guild_id}/threads/active"

    for other <- [private, hidden] do
      assert req(c, :get, "/api/v10/channels/#{other}").status == 404
      assert req(c, :post, "/api/v10/channels/#{other}/messages", %{content: "no"}).status == 404
    end

    assert %{"threads" => [%{"type" => 11, "id" => tid}], "members" => []} =
             json_response(req(c, :get, list), 200)

    assert tid == to_string(id)
    assert %{"parent_id" => parent} = json_response(req(c, :get, path), 200)
    assert parent == to_string(c.public)
    msgs = path <> "/messages"
    overwrite(c, c.public, role(c), [], [:send_messages])
    assert %{"id" => mid} = json_response(req(c, :post, msgs, %{content: "reply"}), 200)
    item = msgs <> "/" <> mid
    assert req(c, :patch, item, %{content: "edited"}).status == 200
    assert %{"content" => "edited"} = json_response(req(c, :get, item), 200)
    overwrite(c, c.public, role(c), [], [:read_history, :send_messages_in_threads])
    assert req(c, :get, msgs).status == 403
    assert req(c, :delete, item).status == 403
    assert req(c, :post, msgs, %{content: "bad"}).status == 403
    overwrite(c, c.public, role(c), [:send_messages_in_threads, :read_history], [])

    for opts <- [[locked: true], [locked: false, archived: true]] do
      patch_thread(c, id, opts)
      assert req(c, :get, item).status == 200
      assert req(c, :post, msgs, %{content: "bad"}).status == 403
      assert req(c, :patch, item, %{content: "bad"}).status == 403
      assert req(c, :delete, item).status == 403
    end

    assert %{"threads" => []} = json_response(req(c, :get, list), 200)
    archive = "/api/v10/channels/#{c.public}/threads/archived/public"

    assert %{"threads" => [%{"id" => ^tid}], "has_more" => false} =
             json_response(req(c, :get, archive), 200)

    assert req(c, :get, archive <> "?before=bad").status == 400
    patch_thread(c, id, archived: false)
    assert req(c, :delete, item).status == 204
  end

  test "дополнительное право запрашивает разработчик, подтверждает сообщество", c do
    grant(c, use_role: true)
    installation = %{c.request | use_role: true, thread_send: true}
    assert {:error, _} = Bots.guild(c.owner_id, :install, installation)

    assert {:ok, ""} =
             Bots.manage(c.owner_id, %I.ManageApplicationBotRequest{
               application_id: c.request.application_id,
               action: :BOT_ACTION_REQUEST_PERMISSIONS,
               request_thread_send: true
             })

    assert {:ok, [%{thread_send: false}]} = Bots.guild(c.owner_id, :list, c.request)
    assert {:ok, :ok} = Bots.guild(c.owner_id, :install, installation)
    assert {:ok, [%{thread_send: true}]} = Bots.guild(c.owner_id, :list, c.request)
  end

  test "новостные ветки и посты форумов доступны, запись в родительский форум закрыта", c do
    grant(c, use_role: true)

    {:ok, _} =
      guild(c, "UpdateChannel", %G.UpdateChannelRequest{
        guild_id: c.guild_id,
        channel_id: c.public,
        kind: :CHANNEL_KIND_NEWS
      })

    news = thread(c, c.public)
    assert %{"type" => 10} = json_response(req(c, :get, "/api/v10/channels/#{news}"), 200)

    {:ok, %{channel: ch}} =
      guild(c, "CreateChannel", %G.CreateChannelRequest{
        guild_id: c.guild_id,
        kind: :CHANNEL_KIND_FORUM,
        name: "forum"
      })

    post = %M.CreateForumPostRequest{
      channel_id: ch.channel_id,
      name: "post",
      content: "topic",
      nonce: 42
    }

    {:ok, %{message: msg}} =
      call(c.conn, "kitsulan.message.v1.MessageService", "CreateForumPost", post, token: c.owner)

    assert req(c, :post, "/api/v10/channels/#{ch.channel_id}/messages", %{content: "bad"}).status ==
             404

    assert req(c, :post, "/api/v10/channels/#{msg.channel_id}/messages", %{content: "good"}).status ==
             200
  end

  if System.get_env("KL_DISCORD_PYTHON") do
    test "discord.py отправляет файл без текста и меняет вложения", c do
      KitsulanWeb.TestMedia.node_for_media()
      grant(c, use_role: true)
      path = Path.expand("../support/discord_files.py", __DIR__)

      {out, status} =
        System.cmd(
          System.fetch_env!("KL_DISCORD_PYTHON"),
          [path, to_string(c.port), to_string(c.public)],
          env: [{"KL_TEST_BOT_TOKEN", c.token}],
          stderr_to_stdout: true
        )

      assert status == 0, out
    end
  end

  if System.get_env("KL_DISCORD_REST_MODULES") do
    @tag timeout: 30_000
    test "настоящий @discordjs/rest через HTTP и Endpoint", c do
      grant(c, history: true, use_role: true)
      KitsulanWeb.TestMedia.node_for_media()
      path = Path.expand("../support/discord_rest.cjs", __DIR__)
      args = Enum.map([c.port, c.guild_id, c.public, c.bot, thread(c, c.public)], &to_string/1)

      {output, status} =
        System.cmd("node", [path | args],
          env: [
            {"NODE_PATH", System.fetch_env!("KL_DISCORD_REST_MODULES")},
            {"KL_TEST_BOT_TOKEN", c.token}
          ],
          stderr_to_stdout: true
        )

      assert status == 0, output
      assert output =~ "OK"
    end
  end
end
