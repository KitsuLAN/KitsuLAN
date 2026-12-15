defmodule Kitsulan.News.Delivery do
  @moduledoc """
  Доставка публикаций новостных каналов (Р359): очередь `crosspost_ops` пишут функции потока и триггеры
  базы (`NewsChannels`), этот процесс у лидера кластера проходит её по порядку раз в полминуты и сразу
  после публикации (`kick/0`). Операция не прошла — эта и следующие той же копии ждут прохода, остальные
  идут: ни одна не теряется при перезапуске ядра.

  - **Доставка** (1): исходное ещё опубликовано, подписка есть, подписавший ещё видит новостной канал, 18+
    — только в 18+. Файлы и картинки превью — копиями в неймспейс получателя (как пересылка, Р351;
    оставшийся только торрентом файл в копию не идёт, большой — по правилам размещения получателя для
    подписавшего), роли в тексте — именами, упоминания никого не зовут. Копию пишет сообщество получателя.
  - **Синхронизация** (2): текст, превью и убранные из исходного файлы — пока подписка есть.
  - **Исходное удалено** (3): копия без текста, файлов и превью, с пометкой — и после отписки.
  """

  use GenServer

  import Ecto.Query

  require Logger

  alias Kitsulan.{Error, Files, Instance, Messages, Repo}
  alias Kitsulan.Files.Placement
  alias Kitsulan.Guilds.Channel, as: GuildChannel
  alias Kitsulan.Guilds.{Guild, Mature, Role, Server}
  alias Kitsulan.Identity.User
  alias Kitsulan.Messages.{Message, Store}
  alias Kitsulan.News.{Commands, Follow}

  @interval_ms 30_000
  @batch 50
  @role_mention ~r/<@&(\d+)>/

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Пройти очередь сейчас; возвращает, сколько операций выполнено."
  @spec drain() :: non_neg_integer()
  def drain do
    rows =
      Repo.all(
        from o in "crosspost_ops",
          order_by: o.id,
          limit: @batch,
          select: %{
            id: o.id,
            op: o.op,
            source_channel_id: o.source_channel_id,
            source_message_id: o.source_message_id,
            follow_id: o.follow_id,
            channel_id: o.channel_id,
            message_id: o.message_id
          }
      )

    {done, _stuck} =
      Enum.reduce(rows, {[], MapSet.new()}, fn row, {done, stuck} ->
        key = {row.source_message_id, row.follow_id}

        cond do
          MapSet.member?(stuck, key) -> {done, stuck}
          safely(row) == :ok -> {[row.id | done], stuck}
          true -> {done, MapSet.put(stuck, key)}
        end
      end)

    if done != [], do: Repo.delete_all(from o in "crosspost_ops", where: o.id in ^done)

    if length(rows) == @batch and length(done) == @batch,
      do: length(done) + drain(),
      else: length(done)
  end

  @doc "Новая публикация (или правка опубликованного): пройти очередь сейчас — у лидера кластера."
  @spec kick() :: :ok
  def kick do
    if interval() != nil do
      for node <- [node() | Node.list()], do: send({__MODULE__, node}, :drain)
    end

    :ok
  end

  @impl true
  def init(_opts) do
    schedule()
    {:ok, nil}
  end

  @impl true
  def handle_info(:drain, state) do
    if Kitsulan.Cluster.leader?(), do: drain()
    {:noreply, state}
  end

  def handle_info(:tick, state) do
    if Kitsulan.Cluster.leader?(), do: drain()
    schedule()
    {:noreply, state}
  end

  # В тестах — без расписания и без `kick/0`: очередь проходят сами тесты (`drain/0`).
  defp interval, do: Application.get_env(:kitsulan, :news_delivery_interval_ms, @interval_ms)

  defp schedule do
    case interval() do
      nil -> :ok
      ms -> Process.send_after(self(), :tick, ms)
    end
  end

  # Сбой одной операции не роняет проход: она ждёт следующего.
  defp safely(row) do
    run(row)
  rescue
    exception ->
      Logger.error(
        "новости: операция #{row.id}: " <> Exception.format(:error, exception, __STACKTRACE__)
      )

      :retry
  end

  # --- Доставка ---

  defp run(%{op: 1} = op) do
    follow = Repo.get(Follow, op.follow_id)
    source = fetch(op.source_channel_id, op.source_message_id)

    with %Follow{} <- follow,
         %Message{published_at: %DateTime{}} <- source,
         %User{} = creator <- allowed(follow) do
      deliver(follow, creator, source)
    else
      _skip -> :ok
    end
  end

  # --- Синхронизация: пока подписка есть ---

  defp run(%{op: 2} = op) do
    follow = Repo.get(Follow, op.follow_id)
    copy = fetch(op.channel_id, op.message_id)

    cond do
      is_nil(follow) or is_nil(copy) or deleted?(copy) ->
        :ok

      true ->
        case fetch(op.source_channel_id, op.source_message_id) do
          nil -> mark_deleted(copy)
          source -> sync(follow, copy, source)
        end
    end
  end

  # --- Исходное удалено: и после отписки ---

  defp run(%{op: 3} = op) do
    case fetch(op.channel_id, op.message_id) do
      nil -> :ok
      copy -> if deleted?(copy), do: :ok, else: mark_deleted(copy)
    end
  end

  # Источника больше нет (`source_info/2` — `:ok`) — доставлять нечего.
  defp deliver(follow, creator, source) do
    namespace = Files.namespace(follow.guild_id, follow.channel_id)

    with {:ok, info} <- source_info(follow, source),
         {:ok, files} <- copy_files(follow, creator, namespace, source),
         {:ok, embeds, images} <- copy_embeds(namespace, embeds(source), [], files) do
      copy = %{
        content: plain_roles(source),
        attachments: files,
        stickers: source.stickers,
        embeds: embeds,
        crosspost: info,
        follow_id: follow.id,
        source_channel_id: source.channel_id,
        source_message_id: source.id
      }

      case Server.run(follow.guild_id, {Commands, :deliver, [follow.channel_id, copy]}) do
        {:ok, :delivered} ->
          :ok

        # Копия уже есть или канала нет: скопированное не нужно.
        {:ok, _duplicate_or_gone} ->
          release(files ++ images)
          :ok

        {:error, %Error{code: :not_found}} ->
          release(files ++ images)
          :ok

        {:error, _error} ->
          release(files ++ images)
          :retry
      end
    end
  end

  defp sync(follow, copy, source) do
    namespace = Files.namespace(follow.guild_id, follow.channel_id)
    remove = removed(copy.attachments, source.attachments)
    content = plain_roles(source)

    with {:ok, embeds, images} <- copy_embeds(namespace, embeds(source), copy.embeds, []) do
      if content == copy.content and embeds == copy.embeds and remove == [] do
        :ok
      else
        apply_sync(
          copy,
          %{content: content, embeds: embeds, crosspost: copy.crosspost, remove: remove},
          images
        )
      end
    end
  end

  defp mark_deleted(copy) do
    apply_sync(
      copy,
      %{
        content: "",
        embeds: [],
        crosspost: Map.put(copy.crosspost, "source_deleted", true),
        remove: Enum.to_list(0..(length(copy.attachments) - 1)//1)
      },
      []
    )
  end

  defp apply_sync(copy, changes, images) do
    with {:ok, guild_id} <- Messages.route(copy.channel_id),
         {:ok, _synced} <-
           Server.run(guild_id, {Commands, :sync, [copy.channel_id, copy.id, changes]}) do
      :ok
    else
      {:error, %Error{code: :not_found}} ->
        release(images)
        :ok

      {:error, _error} ->
        release(images)
        :retry
    end
  end

  # Доставка — пока подписавший видит новостной канал; из 18+ — только в 18+, с предупреждением — в 18+ или с
  # предупреждением (Р364). Ответ — подписавший или nil.
  defp allowed(%Follow{creator_id: nil}), do: nil

  defp allowed(follow) do
    with :ok <-
           Messages.authorize(
             follow.source_guild_id,
             follow.creator_id,
             follow.source_channel_id,
             [
               :view_channel,
               :read_history
             ]
           ),
         true <- content_allowed?(follow) do
      Repo.get(User, follow.creator_id)
    else
      _ -> nil
    end
  end

  defp content_allowed?(follow) do
    channels =
      Map.new(
        Repo.all(
          from c in GuildChannel,
            join: g in Guild,
            on: g.id == c.guild_id,
            where:
              c.id in ^[follow.source_channel_id, follow.channel_id] and is_nil(c.deleted_at),
            select: {c.id, {g, c}}
        )
      )

    case {channels[follow.source_channel_id], channels[follow.channel_id]} do
      {_source, nil} ->
        false

      {nil, _target} ->
        true

      {{source_guild, source}, {guild, target}} ->
        source = %{
          adult: Mature.adult?(source_guild, source),
          warned: Mature.warned?(source_guild, source)
        }

        Mature.follow_rule(source, guild, target) == :ok
    end
  end

  # Источник копии на момент доставки: подписка, исходное, имена, значок.
  defp source_info(follow, source) do
    case Repo.one(
           from c in GuildChannel,
             join: g in Guild,
             on: g.id == c.guild_id,
             where: c.id == ^source.channel_id,
             select: {g.name, g.icon_blake3, c.name}
         ) do
      {guild_name, icon, channel_name} ->
        {:ok,
         %{
           "follow_id" => follow.id,
           "guild_id" => follow.source_guild_id,
           "channel_id" => source.channel_id,
           "message_id" => source.id,
           "guild_name" => guild_name,
           "channel_name" => channel_name,
           "guild_icon" => icon && Base.encode16(icon, case: :lower),
           "source_deleted" => false
         }}

      nil ->
        :ok
    end
  end

  # Файлы исходного — копиями в неймспейс получателя; оставшийся только торрентом — без него.
  defp copy_files(_follow, _creator, _namespace, %Message{attachments: []}), do: {:ok, []}

  defp copy_files(follow, creator, namespace, source) do
    # Большие файлы копии держит узел по правилам размещения получателя — как для подписавшего.
    hold = %{
      large: Instance.limits().large_attachment_bytes,
      decide: Placement.decider(creator, follow.guild_id, follow.channel_id)
    }

    source.attachments
    |> Enum.reduce_while({:ok, []}, fn file, {:ok, done} ->
      ref = %{
        blake3: Base.decode16!(file["blake3"], case: :lower),
        name: file["name"] || "file",
        spoiler: file["spoiler"] == true,
        sensitive: file["sensitive"] == true,
        description: file["description"] || "",
        from: file["ns"]
      }

      case Files.attach(namespace, [ref], 1, hold) do
        {:ok, [copy]} -> {:cont, {:ok, [Map.delete(copy, "torrent") | done]}}
        {:error, %Error{reason: :node_copy_gone}} -> {:cont, {:ok, done}}
        {:error, _error} -> {:halt, {:retry, done}}
      end
    end)
    |> case do
      {:ok, done} ->
        {:ok, Enum.reverse(done)}

      {:retry, done} ->
        release(done)
        :retry
    end
  end

  # Картинки превью — копиями в неймспейс получателя; уже скопированные в копию — те же. Ответ — превью
  # и новые копии картинок: при неудаче их ссылки снимаются вместе с `extra`.
  defp copy_embeds(namespace, embeds, current, extra) do
    have =
      for %{"image" => %{"blake3" => hex} = image} <- current, into: %{}, do: {hex, image}

    embeds
    |> Enum.reduce_while({:ok, [], []}, fn embed, {:ok, done, images} ->
      case embed["image"] do
        %{"blake3" => hex} = image ->
          case have[hex] do
            %{} = copied ->
              {:cont, {:ok, [%{embed | "image" => copied} | done], images}}

            nil ->
              case Files.copy_image(namespace, image) do
                {:ok, copy} ->
                  {:cont, {:ok, [%{embed | "image" => copy} | done], [copy | images]}}

                {:error, _error} ->
                  {:halt, {:retry, images}}
              end
          end

        _ ->
          {:cont, {:ok, [embed | done], images}}
      end
    end)
    |> case do
      {:ok, done, images} ->
        {:ok, Enum.reverse(done), images}

      {:retry, images} ->
        release(images ++ extra)
        :retry
    end
  end

  defp embeds(%Message{embeds_suppressed: true}), do: []
  defp embeds(%Message{embeds: embeds}), do: embeds

  # Места вложений копии, которых в исходном больше нет (по BLAKE3, с повторами).
  defp removed(copy_files, source_files) do
    left = Enum.frequencies_by(source_files, & &1["blake3"])

    copy_files
    |> Enum.with_index()
    |> Enum.reduce({[], left}, fn {file, index}, {remove, left} ->
      case Map.get(left, file["blake3"], 0) do
        0 -> {[index | remove], left}
        n -> {remove, Map.put(left, file["blake3"], n - 1)}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  # Упоминания ролей в копии — именами: роли источника в чужом сообществе ничего не значат.
  defp plain_roles(%Message{content: content}) do
    ids =
      for [_, id] <- Regex.scan(@role_mention, content), uniq: true, do: String.to_integer(id)

    if ids == [] do
      content
    else
      names = Map.new(Repo.all(from r in Role, where: r.id in ^ids, select: {r.id, r.name}))

      Regex.replace(@role_mention, content, fn token, id ->
        case names[String.to_integer(id)] do
          nil -> token
          name -> "@" <> name
        end
      end)
    end
  end

  defp deleted?(%Message{crosspost: %{"source_deleted" => true}}), do: true
  defp deleted?(_copy), do: false

  defp fetch(channel_id, message_id) do
    case Store.fetch(channel_id, message_id) do
      {:ok, message} -> message
      {:error, _} -> nil
    end
  end

  defp release([]), do: :ok
  defp release(files), do: Repo.transaction(fn -> Files.release!(files) end)
end
