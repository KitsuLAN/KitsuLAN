defmodule Kitsulan.Identity.Export do
  @moduledoc "Р403. Личная выгрузка. Подписанный курсор ограничен аккаунтом, устройством и сроком."
  import Ecto.Query
  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Guilds.{Guild, Member}
  alias Kitsulan.Identity.{Connections, Email, SelfService, User}
  alias Kitsulan.Messages.Message
  alias Kitsulan.Relationships.{Block, Friends}
  alias Kitsulan.Settings.{AccountFields, NotificationSetting, UserSetting}
  alias KitsulanWeb.Endpoint
  @page 100
  @salt "account-export-v1"

  def page(uid, did, %{cursor: ""} = r) do
    with :ok <- SelfService.confirm(uid, r) do
      # Метку inserted_at сообщений выставляет PostgreSQL. Используем те же часы,
      # чтобы последнее сообщение не пропадало из-за расхождения времени узлов.
      %{rows: [[start]]} = Repo.query!("SELECT clock_timestamp()")
      account = account(uid) |> Map.put(:exported_at, start) |> json()
      read(uid, did, start, 0, 0, account)
    end
  end

  def page(uid, did, r) do
    with {:ok, {^uid, ^did, start, channel, id}} <-
           Phoenix.Token.verify(Endpoint, @salt, r.cursor, max_age: 900),
         true <- DateTime.diff(DateTime.utc_now(), start) < 900 do
      read(uid, did, start, channel, id, "")
    else
      _ -> {:error, Error.invalid("cursor", "Запросите выгрузку заново")}
    end
  end

  defp read(uid, did, start, channel, id, account) do
    # Не загружаем снимки пересланных сообщений, превью ссылок и данные других авторов.
    rows =
      Repo.all(
        from m in Message,
          where: m.author_id == ^uid and m.kind == :default and m.inserted_at <= ^start,
          where: fragment("(?, ?) > (?, ?)", m.channel_id, m.id, ^channel, ^id),
          order_by: [m.channel_id, m.id],
          limit: ^(@page + 1),
          select:
            map(m, [
              :channel_id,
              :id,
              :content,
              :inserted_at,
              :edited_at,
              :reply_to_id,
              :attachments
            ])
      )

    {items, rest} = Enum.split(rows, @page)

    cursor =
      case rest do
        [] ->
          ""

        _ ->
          last = List.last(items)
          Phoenix.Token.sign(Endpoint, @salt, {uid, did, start, last.channel_id, last.id})
      end

    messages =
      Enum.map(items, fn row ->
        Map.update!(row, :attachments, fn files ->
          Enum.map(
            files,
            &Map.take(&1, ~w(name size mime width height description spoiler pinned))
          )
        end)
      end)

    {:ok, %{account_json: account, messages_json: json(messages), next_cursor: cursor}}
  end

  defp account(uid) do
    profile =
      Repo.get!(User, uid)
      |> Map.take(
        ~w(id username display_name bio pronouns mention_flags accent_color timezone timezone_privacy_flags hidden_instance_badges hide_admin_badge inserted_at)a
      )

    settings = Repo.get(UserSetting, uid) || %UserSetting{}
    {:ok, fields} = AccountFields.dump(settings.fields)

    notifications =
      Repo.all(
        from n in NotificationSetting,
          where: n.user_id == ^uid,
          select:
            map(
              n,
              ~w(guild_id channel_id level muted muted_until suppress_everyone suppress_roles hide_new_posts unread_badges hide_unread_badge hide_muted_channels collapsed)a
            )
      )

    guilds =
      Repo.all(
        from m in Member,
          join: g in Guild,
          on: g.id == m.guild_id,
          where: m.user_id == ^uid and is_nil(g.deleted_at),
          select: %{
            id: g.id,
            name: g.name,
            owner: g.owner_id == ^uid,
            joined_at: m.joined_at,
            nickname: m.nickname,
            bio: m.bio,
            pronouns: m.pronouns,
            mention_flags: m.mention_flags,
            accent_color: m.accent_color
          }
      )

    %{
      format_version: 1,
      profile: profile,
      settings: Map.new(fields, fn {name, [value, _]} -> {name, value} end),
      preferences_base64: Base.encode64(settings.preferences || ""),
      notifications: notifications,
      email_status: Email.status(uid),
      connections: Connections.list(uid, uid),
      authorized_applications: Kitsulan.OAuth.grants(uid),
      applications: Kitsulan.DeveloperApplications.metadata(uid),
      relationships: Friends.list(uid),
      blocked_ids:
        Repo.all(from b in Block, where: b.user_id == ^uid and b.blocked, select: b.blocked_id),
      communities: guilds
    }
  end

  defp json(data), do: data |> safe() |> Jason.encode!()
  defp safe(%_{} = v), do: v

  defp safe(v) when is_map(v),
    do:
      Map.new(v, fn {k, x} ->
        {k,
         if(to_string(k) == "id" or String.ends_with?(to_string(k), "_id"),
           do: x && to_string(x),
           else: safe(x)
         )}
      end)

  defp safe(v) when is_list(v), do: Enum.map(v, &safe/1)
  defp safe(v) when is_integer(v) and v > 9_007_199_254_740_991, do: to_string(v)
  defp safe(v), do: v
end
