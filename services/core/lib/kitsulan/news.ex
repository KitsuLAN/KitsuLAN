defmodule Kitsulan.News do
  @moduledoc """
  Новостные каналы (Р359, паритет с Fluxer 1.1). Новостной канал — текстовый, сообщения которого
  публикуют подписчикам; подписчик — текстовый канал любого сообщества инстанса.

  - **Публикация** (`publish/3`) — команда сообщества новостного канала (`Kitsulan.News.Commands`): отметка
    и доставка каждому подписчику — в очередь `crosspost_ops`; копии доносит `Kitsulan.News.Delivery`.
  - **Подписка** (`follow/3`) — новостной канал проверяет его сообщество (видит ли человек канал, что за
    канал), подписку пишет сообщество канала-получателя. Подписки канала — `follows/2`, отписка —
    `unfollow/3`, сколько подписчиков — `stats/2`.
  - Новостной стал текстовым — подписки на него уходят (`drop_followers!/1`); канал удалён — уходят его
    подписки в обе стороны (`drop_channel!/1`); подписанный канал новостным не становится
    (`follows_others?/1`).
  """

  import Ecto.Query

  alias Kitsulan.{Error, Messages, Repo}
  alias Kitsulan.Guilds.Channel, as: GuildChannel
  alias Kitsulan.Guilds.{Guild, Server}
  alias Kitsulan.News.{Commands, Delivery, Follow}

  @typedoc "Подписка для ответа: с нынешними именами и значком источника."
  @type view :: %{
          follow_id: non_neg_integer(),
          guild_id: non_neg_integer(),
          channel_id: non_neg_integer(),
          source_guild_id: non_neg_integer(),
          source_channel_id: non_neg_integer(),
          source_guild_name: String.t(),
          source_channel_name: String.t(),
          source_guild_icon: binary() | nil,
          creator_id: non_neg_integer() | nil,
          created_at: DateTime.t()
        }

  @doc """
  Опубликовать сообщение новостного канала. Ответ — сообщение, `pts` (уже опубликовано — 0) и сообщество
  канала; доставка начинается сразу.
  """
  def publish(actor, channel_id, message_id) do
    with {:ok, guild_id} <- community(channel_id),
         {:ok, result} <-
           Server.run(guild_id, {Commands, :publish, [actor, channel_id, message_id]}) do
      if result.pts > 0, do: Delivery.kick()
      {:ok, Map.put(result, :guild_id, guild_id)}
    end
  end

  @doc "Подписать текстовый канал `target_channel_id` на новостной `source_channel_id`."
  @spec follow(non_neg_integer(), non_neg_integer(), non_neg_integer()) ::
          {:ok, view()} | {:error, Error.t()}
  def follow(actor, source_channel_id, target_channel_id) do
    with {:ok, source_guild} <- community(source_channel_id),
         {:ok, source} <-
           Server.run(source_guild, {Commands, :source, [actor, source_channel_id]}),
         {:ok, target_guild} <- community(target_channel_id),
         {:ok, follow} <-
           Server.run(target_guild, {Commands, :follow, [actor, target_channel_id, source]}) do
      # Новостной мог стать текстовым, пока шла подписка: такая подписка ничего не принесёт.
      case Server.run(source_guild, {Commands, :source, [actor, source_channel_id]}) do
        {:ok, _source} ->
          {:ok, view(follow.id)}

        {:error, _} = error ->
          Repo.delete_all(from f in Follow, where: f.id == ^follow.id)
          error
      end
    end
  end

  @doc "Подписки канала-получателя — с `manage_webhooks` в нём."
  @spec follows(non_neg_integer(), non_neg_integer()) :: {:ok, [view()]} | {:error, Error.t()}
  def follows(actor, channel_id) do
    with {:ok, guild_id} <- community(channel_id),
         :ok <- Messages.authorize(guild_id, actor, channel_id, [:view_channel, :manage_webhooks]) do
      {:ok, Repo.all(views(from f in Follow, where: f.channel_id == ^channel_id))}
    end
  end

  @doc """
  Отписать канал-получатель; уже пришедшие копии остаются. Подписки нет — тоже `:ok`. Командой сообщества
  получателя (`Commands.unfollow/4`): так отписка попадает в журнал действий (Р363).
  """
  def unfollow(actor, channel_id, follow_id) do
    with {:ok, guild_id} <- community(channel_id),
         {:ok, _} <- Server.run(guild_id, {Commands, :unfollow, [actor, channel_id, follow_id]}),
         do: :ok
  end

  @doc "Сколько каналов и сообществ подписано на новостной канал — тем, кто его видит."
  def stats(actor, channel_id) do
    with {:ok, guild_id} <- community(channel_id),
         :ok <- Messages.authorize(guild_id, actor, channel_id, [:view_channel]) do
      {channels, guilds} =
        Repo.one(
          from f in Follow,
            where: f.source_channel_id == ^channel_id,
            select: {count(f.id), count(f.guild_id, :distinct)}
        )

      {:ok, %{channel_count: channels, guild_count: guilds}}
    end
  end

  # --- Для команд каналов (`Kitsulan.Guilds.Commands`) ---

  @doc "Подписан ли канал на новостные каналы: тогда он новостным не становится."
  def follows_others?(channel_id),
    do: Repo.exists?(from f in Follow, where: f.channel_id == ^channel_id)

  @doc "Новостной канал стал текстовым — подписки на него уходят (в транзакции вызывающего)."
  def drop_followers!(channel_id),
    do: Repo.delete_all(from f in Follow, where: f.source_channel_id == ^channel_id)

  @doc "Канал удалён — его подписки уходят в обе стороны (в транзакции вызывающего)."
  def drop_channel!(channel_id),
    do:
      Repo.delete_all(
        from f in Follow, where: f.source_channel_id == ^channel_id or f.channel_id == ^channel_id
      )

  # Канал сообщества; у личного каналов-новостей нет.
  defp community(channel_id) do
    case Messages.route(channel_id) do
      {:ok, 0} -> {:error, Error.new(:not_found, "канал не найден")}
      other -> other
    end
  end

  defp view(follow_id), do: Repo.one!(views(from f in Follow, where: f.id == ^follow_id))

  @doc "Подписка с именами источника; нет — nil (журнал действий, Р363)."
  def view_of(follow_id), do: Repo.one(views(from f in Follow, where: f.id == ^follow_id))

  defp views(query) do
    from f in query,
      join: c in GuildChannel,
      on: c.id == f.source_channel_id,
      join: g in Guild,
      on: g.id == f.source_guild_id,
      order_by: f.id,
      select: %{
        follow_id: f.id,
        guild_id: f.guild_id,
        channel_id: f.channel_id,
        source_guild_id: f.source_guild_id,
        source_channel_id: f.source_channel_id,
        source_guild_name: g.name,
        source_channel_name: c.name,
        source_guild_icon: g.icon_blake3,
        creator_id: f.creator_id,
        created_at: f.inserted_at
      }
  end
end
