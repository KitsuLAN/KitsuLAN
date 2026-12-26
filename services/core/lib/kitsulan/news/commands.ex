defmodule Kitsulan.News.Commands do
  @moduledoc """
  Команды новостных каналов (Р359) в процессе сообщества (`Kitsulan.Guilds.Server.run/2`): права из
  памяти, запись — функциями потока канала (`Kitsulan.Messages.Store`).

  - Публикация — в сообществе новостного канала: своё — с `send_messages`, чужое — ещё с
    `manage_messages`; только обычное сообщение, не ответ, не пересылка, не копия; не больше
    10 в час на канал. Правок опубликованного — не больше 3 в час (`count_edit/2`, его зовут правка
    текста и удаление вложения).
  - Подписка — в сообществе канала-получателя: текстовый канал, `manage_webhooks` в нём; из канала 18+ —
    только в 18+; одна на новостной; не больше 15 на канал. В канал — системное сообщение.
  - Доставка и синхронизация копий — их зовёт очередь (`Kitsulan.News.Delivery`) у писателя канала-
    получателя.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Repo, Snowflake}
  alias Kitsulan.Guilds.{Mature, State}
  alias Kitsulan.Messages.Commands, as: MessageCommands
  alias Kitsulan.Messages.{Message, ReadStates, Store}
  alias Kitsulan.Guilds.Permissions
  alias Kitsulan.News.Follow

  @hour_ms 3_600_000
  @max_publishes 10
  @max_published_edits 3
  @max_follows 15

  @doc "Сколько подписок самое большее у канала-получателя."
  def max_follows, do: @max_follows

  # --- Публикация ---

  @doc "Опубликовать сообщение новостного канала. Уже опубликовано — сообщение и `pts` 0."
  def publish(%State{} = state, actor, channel_id, message_id) do
    with :ok <- news_channel(state, channel_id),
         :ok <-
           MessageCommands.require_channel(state, actor, channel_id, [
             :view_channel,
             :send_messages
           ]),
         {:ok, message} <- Store.fetch(channel_id, message_id),
         :ok <- publishable(message),
         :ok <- author_or_manager(state, actor, message) do
      if message.published_at do
        [message] = Store.with_reactions([message], actor)
        {:ok, %{message: message, pts: 0}, state, []}
      else
        with {:ok, state} <-
               count(
                 state,
                 {:channel, channel_id},
                 @max_publishes,
                 channel_id,
                 "не больше #{@max_publishes} публикаций в час в канале"
               ) do
          {published, pts} = Store.publish!(message)
          published = Store.with_reactors(published)
          people = MessageCommands.people(state, [published])

          {:ok, %{message: published, pts: pts, replies: people.replies}, state,
           [{:message_updated, published, pts, people}]}
        end
      end
    end
  end

  @doc """
  Правка опубликованного (Р359): не больше #{@max_published_edits} в час на сообщение — как у Fluxer.
  Не опубликовано — без счёта.
  """
  @spec count_edit(State.t(), Message.t()) :: {:ok, State.t()} | {:error, Error.t()}
  def count_edit(state, %Message{published_at: nil}), do: {:ok, state}

  def count_edit(state, %Message{} = message),
    do:
      count(
        state,
        {:message, message.channel_id, message.id},
        @max_published_edits,
        message.channel_id,
        "опубликованное правят не больше #{@max_published_edits} раз в час"
      )

  defp news_channel(state, channel_id) do
    case state.channels[channel_id] do
      %{kind: :news} -> :ok
      nil -> {:error, Error.new(:not_found, "канал не найден")}
      _channel -> {:error, Error.invalid("channel_id", "публикуют только в новостном канале")}
    end
  end

  defp publishable(%Message{kind: :default, reply_to_id: nil, forward: nil, crosspost: nil}),
    do: :ok

  defp publishable(_message),
    do:
      {:error,
       Error.invalid(
         "message_id",
         "публикуют только обычное сообщение — не ответ, не пересылку и не копию"
       )}

  defp author_or_manager(state, actor, message) do
    if message.author_id == actor or
         Permissions.has?(
           Permissions.in_channel(state, actor, message.channel_id),
           :manage_messages
         ),
       do: :ok,
       else: {:error, Error.new(:permission_denied, "чужое публикует право manage_messages")}
  end

  # Сколько раз за час — по ключу; предел — `rate_limited` с тем, когда можно снова.
  defp count(state, key, max, channel_id, text) do
    now = System.monotonic_time(:millisecond)
    recent = state.published |> Map.get(key, []) |> Enum.filter(&(now - &1 < @hour_ms))

    if length(recent) >= max do
      {:error,
       Error.new(:rate_limited, text,
         reason: :publish_rate,
         retry_after_ms: @hour_ms - (now - Enum.min(recent)),
         rate_limit_scope: :channel,
         rate_limit_scope_id: channel_id
       )}
    else
      published =
        state.published
        |> Map.reject(fn {_key, times} -> Enum.all?(times, &(now - &1 >= @hour_ms)) end)
        |> Map.put(key, [now | recent])

      {:ok, %{state | published: published}}
    end
  end

  # --- Подписка ---

  @doc """
  Новостной канал глазами человека, который подписывает на него свой канал: видит ли и что это —
  сообщество, имена, значок, 18+.
  """
  def source(%State{} = state, actor, channel_id) do
    with :ok <- MessageCommands.require_channel(state, actor, channel_id, [:view_channel]),
         :ok <- news_channel(state, channel_id) do
      channel = state.channels[channel_id]

      {:ok,
       %{
         guild_id: state.guild.id,
         channel_id: channel_id,
         guild_name: state.guild.name,
         guild_icon: state.guild.icon_blake3,
         channel_name: channel.name,
         # 18+ и предупреждение — с учётом всего сообщества (Р364).
         adult: Mature.adult?(state.guild, channel),
         warned: Mature.warned?(state.guild, channel)
       }, state, []}
    end
  end

  @doc """
  Отписать канал-получатель (Р359) — с `manage_webhooks` в нём; уже пришедшие копии остаются, подписки нет —
  тоже `:ok`. Командой сообщества получателя — для журнала действий (Р363).
  """
  def unfollow(%State{} = state, actor, channel_id, follow_id) do
    with :ok <-
           MessageCommands.require_channel(state, actor, channel_id, [
             :view_channel,
             :manage_webhooks
           ]) do
      {gone, _} =
        Repo.delete_all(
          from f in Follow, where: f.id == ^follow_id and f.channel_id == ^channel_id
        )

      {:ok, gone, state, []}
    end
  end

  @doc "Подписать текстовый канал `channel_id` этого сообщества на новостной `source` (`source/3`)."
  def follow(%State{} = state, actor, channel_id, source) do
    with :ok <-
           MessageCommands.require_channel(state, actor, channel_id, [
             :view_channel,
             :manage_webhooks
           ]),
         :ok <- text_channel(state, channel_id),
         :ok <- Mature.follow_rule(source, state.guild, state.channels[channel_id]),
         :ok <- not_following(channel_id, source.channel_id),
         :ok <- below_limit(channel_id) do
      info = %{
        "guild_id" => source.guild_id,
        "channel_id" => source.channel_id,
        "guild_name" => source.guild_name,
        "channel_name" => source.channel_name
      }

      {:ok, {follow, sent}} =
        Repo.transaction(fn ->
          follow =
            Repo.insert!(%Follow{
              id: Snowflake.next_id(),
              source_guild_id: source.guild_id,
              source_channel_id: source.channel_id,
              guild_id: state.guild.id,
              channel_id: channel_id,
              creator_id: actor,
              inserted_at: DateTime.utc_now()
            })

          {follow, Store.add_follow_message!(channel_id, state.guild.id, actor, info)}
        end)

      people = MessageCommands.people(state, [sent.message])

      {:ok, follow, state,
       [
         {:message_created, sent.message, sent.pts, people},
         {:read_states_changed, channel_id, %{actor => ReadStates.read_up_to(sent.message.id)}}
       ]}
    end
  end

  defp text_channel(state, channel_id) do
    case state.channels[channel_id] do
      %{kind: :text} -> :ok
      _channel -> {:error, Error.invalid("target_channel_id", "подписывают текстовый канал")}
    end
  end

  defp not_following(channel_id, source_channel_id) do
    if Repo.exists?(
         from f in Follow,
           where: f.channel_id == ^channel_id and f.source_channel_id == ^source_channel_id
       ),
       do:
         {:error,
          Error.new(:already_exists, "канал уже подписан на этот новостной канал",
            reason: :already_following
          )},
       else: :ok
  end

  defp below_limit(channel_id) do
    if Repo.aggregate(from(f in Follow, where: f.channel_id == ^channel_id), :count) >=
         @max_follows,
       do:
         {:error,
          Error.new(:limit_exceeded, "у канала уже #{@max_follows} подписок",
            reason: :follow_limit,
            params: %{max: @max_follows}
          )},
       else: :ok
  end

  # --- Доставка ---

  @doc """
  Копия публикации в канал `channel_id` (`Store.deliver_crosspost!/3`) — `:delivered`. Канала нет или он
  больше не текстовый — `:gone`; копия по этой подписке уже есть — `:duplicate`, без записи.
  """
  def deliver(%State{} = state, channel_id, copy) do
    cond do
      not match?(%{kind: :text}, state.channels[channel_id]) ->
        {:ok, :gone, state, []}

      Repo.exists?(
        from c in "crossposts",
          where:
            c.source_channel_id == ^copy.source_channel_id and
              c.source_message_id == ^copy.source_message_id and c.follow_id == ^copy.follow_id
      ) ->
        {:ok, :duplicate, state, []}

      true ->
        {files, embeds} =
          Kitsulan.Guilds.MediaFilter.apply_checks(
            state,
            channel_id,
            nil,
            copy.attachments,
            copy.embeds,
            Map.get(copy, :checks, %{})
          )

        copy = %{copy | attachments: files, embeds: embeds}
        sent = Store.deliver_crosspost!(channel_id, state.guild.id, copy)
        people = MessageCommands.people(state, [sent.message])
        {:ok, :delivered, state, [{:message_created, sent.message, sent.pts, people}]}
    end
  end

  @doc "Копия вслед за исходным (`Store.sync_crosspost!/3`); копии нет — `:gone`."
  def sync(%State{} = state, channel_id, message_id, changes) do
    {[], cards} =
      Kitsulan.Guilds.MediaFilter.apply_checks(
        state,
        channel_id,
        nil,
        [],
        changes.embeds,
        Map.get(changes, :checks, %{})
      )

    case Store.sync_crosspost!(channel_id, message_id, %{changes | embeds: cards}) do
      nil ->
        {:ok, :gone, state, []}

      {message, pts} ->
        message = Store.with_reactors(message)

        {:ok, :synced, state,
         [{:message_updated, message, pts, MessageCommands.people(state, [message])}]}
    end
  end
end
