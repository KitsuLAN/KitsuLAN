defmodule Kitsulan.Reports.Evidence do
  @moduledoc """
  Цель жалобы и снимок доказательств (Р365) — как у Fluxer (`ReportService`): кто на что может
  пожаловаться и что сохраняется вместе с жалобой.

  **Сообщение** — в канале, историю которого пожаловавшийся читает (`view_channel` и `read_history`;
  в личном — участник), не своё и не системное. Снимок — оно и по 25 сообщений до и после, глазами
  пожаловавшегося; их авторы; профиль автора (с участием в сообществе); канал и сообщество. Копия
  публикации новостного канала (Р359) — жалоба на автора исходного, как у Fluxer
  (`resolveReportedAuthor`): исходного уже нет — жаловаться не на что; автор исходного на копию не
  жалуется. У копий в снимке — их источник (`"crosspost"`).

  **Человек** — не сам пожаловавшийся, учётная запись есть. Сообщество, где он встретился, — если
  пожаловавшийся в нём состоит. Снимок — профиль (с участием в этом сообществе) и сообщество.

  **Сообщество** — живое, не своё; пожаловавшийся — участник, сообщество открыто с главной инстанса
  или у него инвайт этого сообщества. Снимок — карточка сообщества.

  Цели, которой нет или которую пожаловавшийся не видит, — NOT_FOUND одинаково: по ответу не узнать,
  что она есть. Своя цель — INVALID_ARGUMENT, `not_allowed` у поля цели.

  **Файлы** не копируются: жалоба ставит на них свою ссылку в Kitsunebi (`keep_files/1`) — вложения и
  картинки превью сообщений снимка, аватар и баннер профиля, картинки сообщества — и держит, пока
  хранится. Не вышло (узла нет, файла уже нет) — в снимке файл без ссылки (`"kept" => false`). У
  большого файла (Ш6г) копия на узле может уже уйти — тогда он только торрентом, пометка `"copy" =>
  false`: узел отвечает, есть ли копия, на удержание с прежним сроком (срок только растёт — ничего не
  меняется).
  """

  import Ecto.Query

  alias Kitsulan.{Error, Files, Guilds, Messages, Repo, Settings, Snowflake}
  alias Kitsulan.Guilds.{Channel, Guild, Member}
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.Message
  alias Kitsulan.Settings.CustomStatus
  alias Kitsulan.Threads.Thread

  # По 25 до и после — как `MESSAGE_CONTEXT_WINDOW` Fluxer; окно `around` берёт половину до.
  @context 25
  @deleted_flag Bitwise.bsl(1, 3)
  @file_concurrency 8
  @file_timeout 15_000

  @typedoc "Цель, как её прислал клиент."
  @type target ::
          {:message, %{channel_id: non_neg_integer(), message_id: non_neg_integer()}}
          | {:user, %{user_id: non_neg_integer(), guild_id: non_neg_integer()}}
          | {:guild, %{guild_id: non_neg_integer(), invite_code: String.t()}}

  @typedoc "Проверенная цель со снимком; файлы снимка ещё без ссылок жалобы."
  @type gathered :: %{
          target: :message | :user | :guild,
          reported_user_id: non_neg_integer() | nil,
          guild_id: non_neg_integer() | nil,
          channel_id: non_neg_integer() | nil,
          message_id: non_neg_integer() | nil,
          invite_code: String.t() | nil,
          evidence: map()
        }

  @doc "Проверить, может ли `reporter_id` пожаловаться на цель, и снять снимок."
  @spec gather(non_neg_integer(), target()) :: {:ok, gathered()} | {:error, Error.t()}
  def gather(reporter_id, {:message, %{channel_id: channel_id, message_id: message_id}}) do
    with {:ok, guild_id} <- Messages.route(channel_id),
         {:ok, page} <- history(guild_id, reporter_id, channel_id, message_id),
         {:ok, message} <- reported_message(page.messages, message_id),
         {:ok, author_id} <- reported_author(message, reporter_id) do
      guild_id = if guild_id == 0, do: nil, else: guild_id
      users = with_author(page.users, author_id)
      author = Enum.find(users, &(&1.id == author_id))

      {:ok,
       %{
         target: :message,
         reported_user_id: author_id,
         guild_id: guild_id,
         channel_id: channel_id,
         message_id: message_id,
         invite_code: nil,
         evidence: %{
           "captured_at" => now_iso(),
           "channel" => channel(guild_id, channel_id),
           "guild" => guild_id && guild(Repo.get(Guild, guild_id)),
           "messages" => Enum.map(page.messages, &message(&1, message_id, author_id)),
           "users" => people(users, page.members),
           "profile" => author && profile(author, guild_id)
         }
       }}
    end
  end

  def gather(reporter_id, {:user, %{user_id: reporter_id}}),
    do: {:error, Error.invalid("user_id", "на себя пожаловаться нельзя", reason: :not_allowed)}

  def gather(reporter_id, {:user, %{user_id: user_id, guild_id: guild_id}}) do
    with %User{} = user <- Repo.get(User, user_id),
         {:ok, guild} <- context_guild(reporter_id, guild_id) do
      {:ok,
       %{
         target: :user,
         reported_user_id: user_id,
         guild_id: guild && guild.id,
         channel_id: nil,
         message_id: nil,
         invite_code: nil,
         evidence: %{
           "captured_at" => now_iso(),
           "profile" => profile(user, guild && guild.id),
           "guild" => guild && guild(guild)
         }
       }}
    else
      nil -> {:error, Error.new(:not_found, "человек не найден")}
      {:error, error} -> {:error, error}
    end
  end

  def gather(reporter_id, {:guild, %{guild_id: guild_id, invite_code: invite_code}}) do
    case Repo.one(from g in Guild, where: g.id == ^guild_id and is_nil(g.deleted_at)) do
      %Guild{owner_id: ^reporter_id} ->
        {:error,
         Error.invalid("guild_id", "на своё сообщество пожаловаться нельзя", reason: :not_allowed)}

      %Guild{} = guild ->
        invite_code = if invite_code == "", do: nil, else: invite_code

        if member?(guild_id, reporter_id) or guild.join_from_home or
             (invite_code != nil and Guilds.invite_guild_id(invite_code) == guild_id) do
          {:ok,
           %{
             target: :guild,
             reported_user_id: nil,
             guild_id: guild_id,
             channel_id: nil,
             message_id: nil,
             invite_code: invite_code,
             evidence: %{"captured_at" => now_iso(), "guild" => guild(guild)}
           }}
        else
          {:error, Error.new(:not_found, "сообщество не найдено")}
        end

      nil ->
        {:error, Error.new(:not_found, "сообщество не найдено")}
    end
  end

  # Окно истории глазами пожаловавшегося. Чужой канал — «нет», как и канал, которого нет.
  defp history(guild_id, reporter_id, channel_id, message_id) do
    case Messages.history(
           guild_id,
           reporter_id,
           channel_id,
           {:around_id, message_id},
           2 * @context + 1
         ) do
      {:ok, page} -> {:ok, page}
      {:error, %Error{code: :permission_denied}} -> {:error, not_found_message()}
      {:error, error} -> {:error, error}
    end
  end

  defp reported_message(messages, message_id) do
    case Enum.find(messages, &(&1.id == message_id)) do
      # Системные — подписка канала, ветки, вход участника, звонок, релиз: жаловаться не на что.
      %{kind: :default} = message -> {:ok, message}
      _ -> {:error, not_found_message()}
    end
  end

  # Автор, на которого жалоба. У копии публикации (Р359) автора нет — автор исходного, пока оно есть.
  defp reported_author(%{crosspost: %{"source_deleted" => true}}, _reporter_id),
    do: {:error, not_found_message()}

  defp reported_author(
         %{crosspost: %{"channel_id" => channel_id, "message_id" => id}},
         reporter_id
       ) do
    Repo.one(
      from m in Message,
        where: m.channel_id == ^channel_id and m.id == ^id and is_nil(m.crosspost),
        select: m.author_id
    )
    |> not_own(reporter_id)
  end

  defp reported_author(%{author_id: author_id}, reporter_id), do: not_own(author_id, reporter_id)

  defp not_own(nil, _reporter_id), do: {:error, not_found_message()}

  defp not_own(reporter_id, reporter_id),
    do:
      {:error,
       Error.invalid("message_id", "на своё сообщение пожаловаться нельзя", reason: :not_allowed)}

  defp not_own(author_id, _reporter_id), do: {:ok, author_id}

  # Автора исходного копии в окне истории нет — дописать.
  defp with_author(users, author_id) do
    if Enum.any?(users, &(&1.id == author_id)) do
      users
    else
      users ++ List.wrap(Repo.get(User, author_id))
    end
  end

  defp not_found_message, do: Error.new(:not_found, "сообщение не найдено")

  # Сообщество, где встретился человек: пожаловавшийся — его участник; 0 — без сообщества.
  defp context_guild(_reporter_id, 0), do: {:ok, nil}

  defp context_guild(reporter_id, guild_id) do
    with true <- member?(guild_id, reporter_id),
         %Guild{deleted_at: nil} = guild <- Repo.get(Guild, guild_id) do
      {:ok, guild}
    else
      _ -> {:error, Error.new(:not_found, "сообщество не найдено")}
    end
  end

  defp member?(guild_id, user_id),
    do: Repo.exists?(from m in Member, where: m.guild_id == ^guild_id and m.user_id == ^user_id)

  # --- Снимок ---

  # У копии публикации автор — только у той, на которую жалоба (автор исходного); у остальных — источник.
  defp message(message, reported_id, reported_author_id) do
    reported = message.id == reported_id

    %{
      "id" => message.id,
      "author_id" => if(reported, do: reported_author_id, else: message.author_id),
      "reported" => reported,
      "kind" => Atom.to_string(message.kind),
      "content" => message.content,
      "created_at_ms" => Snowflake.parse(message.id).unix_ms,
      "edited_at" => message.edited_at && DateTime.to_iso8601(message.edited_at),
      "reply_to_id" => message.reply_to_id,
      "attachments" => message.attachments,
      "embeds" => message.embeds,
      "stickers" => message.stickers,
      "forward" => message.forward,
      "crosspost" => message.crosspost
    }
  end

  defp people(users, members) do
    nicknames = Map.new(members, &{&1.user_id, &1.nickname})

    Map.new(users, fn user ->
      {Integer.to_string(user.id),
       %{
         "id" => user.id,
         "username" => user.username,
         "display_name" => user.display_name,
         "nickname" => Map.get(nicknames, user.id, ""),
         "avatar" => hex(user.avatar_blake3),
         "deleted" => deleted?(user)
       }}
    end)
  end

  # Профиль на момент жалобы — `snapshotUserProfile` Fluxer; удалённой учётной записи — только id.
  defp profile(%User{} = user, guild_id) do
    if deleted?(user) do
      %{"id" => user.id, "deleted" => true}
    else
      {status, _version} = Settings.custom_status(Settings.user_settings(user.id))

      %{
        "id" => user.id,
        "deleted" => false,
        "username" => user.username,
        "display_name" => user.display_name,
        "bio" => user.bio,
        "pronouns" => user.pronouns,
        "custom_status" =>
          case CustomStatus.live(status) do
            %{text: text, emoji: emoji} -> %{"text" => text, "emoji" => emoji}
            nil -> nil
          end,
        "avatar" => image(user.avatar_blake3),
        "banner" => image(user.banner_blake3),
        "member" => guild_id && member(guild_id, user.id)
      }
    end
  end

  defp member(guild_id, user_id) do
    case Repo.one(from m in Member, where: m.guild_id == ^guild_id and m.user_id == ^user_id) do
      nil ->
        nil

      member ->
        %{
          "guild_id" => guild_id,
          "nickname" => member.nickname,
          "joined_at" => member.joined_at && DateTime.to_iso8601(member.joined_at)
        }
    end
  end

  defp guild(nil), do: nil

  defp guild(%Guild{} = guild) do
    %{
      "id" => guild.id,
      "name" => guild.name,
      "description" => guild.description,
      "owner_id" => guild.owner_id,
      "vanity_code" => guild.vanity_code,
      "nsfw" => guild.nsfw,
      "icon" => image(guild.icon_blake3),
      "banner" => image(guild.banner_blake3),
      "splash" => image(guild.splash_blake3),
      "embed_splash" => image(guild.embed_splash_blake3)
    }
  end

  defp channel(nil, channel_id), do: %{"id" => channel_id, "direct" => true}

  defp channel(_guild_id, channel_id) do
    name =
      case Repo.get(Channel, channel_id) do
        %Channel{name: name} ->
          name

        nil ->
          case Repo.get(Thread, channel_id) do
            %Thread{name: name} -> name
            nil -> nil
          end
      end

    %{"id" => channel_id, "direct" => false, "name" => name}
  end

  # Картинка профиля или сообщества — в неймспейсе инстанса (Р22, Р282).
  defp image(nil), do: nil
  defp image(hash), do: %{"ns" => Files.profile_namespace(), "blake3" => hex(hash)}

  defp hex(nil), do: nil
  defp hex(hash), do: Base.encode16(hash, case: :lower)

  defp deleted?(%User{flags: flags, deleted_at: deleted_at}),
    do: deleted_at != nil or Bitwise.band(flags, @deleted_flag) != 0

  defp now_iso, do: DateTime.utc_now() |> DateTime.to_iso8601()

  # --- Файлы ---

  @doc """
  Поставить ссылки жалобы на файлы снимка. Возвращает снимок с пометками у файлов (`"kept"`, у
  большого — `"copy"`) и список файлов со ссылкой (`[%{"ns", "blake3"}]`) — их жалоба отпускает,
  когда её удаляют. Один и тот же файл — одна ссылка.
  """
  @spec keep_files(map()) :: {map(), [map()]}
  def keep_files(evidence) do
    files = evidence |> files() |> Enum.uniq_by(&{&1["ns"], &1["blake3"]})

    marks =
      if Files.url() == nil do
        %{}
      else
        files
        |> Task.async_stream(&{{&1["ns"], &1["blake3"]}, keep(&1)},
          max_concurrency: @file_concurrency,
          timeout: @file_timeout,
          on_timeout: :kill_task
        )
        |> Enum.reduce(%{}, fn
          {:ok, {key, mark}}, acc -> Map.put(acc, key, mark)
          {:exit, _reason}, acc -> acc
        end)
      end

    kept = for {{ns, hex}, %{"kept" => true}} <- marks, do: %{"ns" => ns, "blake3" => hex}
    {mark_files(evidence, marks), kept}
  end

  # Ссылка на файл; у большого без закрепа — есть ли ещё копия на узле.
  defp keep(%{"ns" => ns, "blake3" => hex} = file) do
    with {:ok, hash} <- Base.decode16(hex, case: :lower),
         {:ok, _info} <- Files.reference(ns, hash) do
      %{"kept" => true}
      |> Map.merge(copy(file, ns, hash))
    else
      _ -> %{"kept" => false}
    end
  end

  defp copy(%{"pinned" => true}, _ns, _hash), do: %{}

  defp copy(%{"node_until" => until}, ns, hash) when is_integer(until) do
    case Files.hold(ns, hash, %{until: until}) do
      {:ok, %{"on_node" => false}} -> %{"copy" => false}
      _ -> %{}
    end
  end

  defp copy(_file, _ns, _hash), do: %{}

  @doc "Файлы снимка: вложения и картинки превью сообщений, картинки профиля и сообщества."
  @spec files(map()) :: [map()]
  def files(evidence) do
    messages =
      for message <- evidence["messages"] || [],
          file <-
            (message["attachments"] || []) ++
              for(%{"image" => %{} = image} <- message["embeds"] || [], do: image),
          do: file

    profile = evidence["profile"] || %{}
    guild = evidence["guild"] || %{}

    messages ++
      Enum.reject(
        [
          profile["avatar"],
          profile["banner"],
          guild["icon"],
          guild["banner"],
          guild["splash"],
          guild["embed_splash"]
        ],
        &is_nil/1
      )
  end

  defp mark_files(evidence, marks) do
    mark = fn
      %{"ns" => ns, "blake3" => hex} = file ->
        Map.merge(file, Map.get(marks, {ns, hex}, %{"kept" => false}))

      other ->
        other
    end

    evidence
    |> update_in_list("messages", fn message ->
      message
      |> Map.update("attachments", [], &Enum.map(&1, mark))
      |> Map.update("embeds", [], fn embeds ->
        Enum.map(embeds, fn
          %{"image" => %{} = image} = embed -> %{embed | "image" => mark.(image)}
          embed -> embed
        end)
      end)
    end)
    |> update_present("profile", fn profile ->
      profile |> update_present("avatar", mark) |> update_present("banner", mark)
    end)
    |> update_present("guild", fn guild ->
      Enum.reduce(~w(icon banner splash embed_splash), guild, &update_present(&2, &1, mark))
    end)
  end

  defp update_in_list(map, key, fun) do
    case map do
      %{^key => list} when is_list(list) -> %{map | key => Enum.map(list, fun)}
      _ -> map
    end
  end

  defp update_present(map, key, fun) do
    case map do
      %{^key => value} when value != nil -> %{map | key => fun.(value)}
      _ -> map
    end
  end
end
