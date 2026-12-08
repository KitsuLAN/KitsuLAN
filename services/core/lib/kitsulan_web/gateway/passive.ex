defmodule KitsulanWeb.Gateway.Passive do
  @moduledoc """
  Пассивный режим сессии (Р367, `Sync.passive` и кадр `Focus`): что из событий сообществ приходит
  целиком, а что становится головой канала (`ChannelHeads`). Состояние живёт в сессии
  (`KitsulanWeb.Gateway.Session`); здесь — решения.

  Целиком — каналы и ветки в фокусе, каналы с явно выбранными «все сообщения» (Р373: первый явный
  уровень в цепочке ветка → канал → категория → сообщество → умолчание сообщества; «наследовать» до
  конца — как «только упоминания») и сообщения с упоминанием получателя, любой роли или @everyone.
  Остальное о сообщениях — правки, удаления, реакции, закрепы — голова канала.
  """

  # Сколько каналов фокуса сервер смотрит (`Focus.channel_ids`).
  @max_focus 4

  # * on — режим включён; guild_id и channels — фокус;
  # * levels — уровни уведомлений человека: {guild_id, channel_id | nil} => уровень
  #   (`Kitsulan.Settings.NotificationSetting`, nil — сообщество целиком);
  # * defaults — умолчание сообщества; parents — guild_id => %{канал или ветка => родитель}.
  defstruct on: false,
            guild_id: 0,
            channels: MapSet.new(),
            levels: %{},
            defaults: %{},
            parents: %{}

  @type t :: %__MODULE__{}

  @doc "Начало сессии: режим из `Sync.passive` и уровни уведомлений человека."
  @spec new(boolean(), [Kitsulan.Settings.NotificationSetting.t()]) :: t()
  def new(on, notifications),
    do: Enum.reduce(notifications, %__MODULE__{on: on}, &setting(&2, &1))

  @doc "Кадр `Focus`: режим и фокус заменяют прежние."
  @spec focus(t(), boolean(), non_neg_integer(), [non_neg_integer()]) :: t()
  def focus(passive, on, guild_id, channel_ids) do
    %{
      passive
      | on: on,
        guild_id: guild_id,
        channels: channel_ids |> Enum.take(@max_focus) |> MapSet.new()
    }
  end

  @doc "Уровень уведомлений изменился (событие потока аккаунта)."
  @spec setting(t(), Kitsulan.Settings.NotificationSetting.t()) :: t()
  def setting(passive, %{guild_id: nil}), do: passive

  def setting(passive, setting),
    do: put_in(passive.levels[{setting.guild_id, setting.channel_id}], setting.level)

  @doc "Снимок сообщества: умолчание уведомлений и родители каналов и веток."
  @spec snapshot(t(), Kitsulan.Guilds.Snapshot.t()) :: t()
  def snapshot(passive, snapshot) do
    guild_id = snapshot.guild.id

    parents =
      Map.new(
        for(c <- snapshot.channels, do: {c.id, c.parent_id}) ++
          for(view <- snapshot.threads, do: {view.thread.id, view.thread.parent_id})
      )

    %{
      passive
      | defaults: Map.put(passive.defaults, guild_id, snapshot.guild.default_notification_level),
        parents: Map.put(passive.parents, guild_id, parents)
    }
  end

  @doc "Сообщество ушло — его не помнить."
  @spec forget(t(), non_neg_integer()) :: t()
  def forget(passive, guild_id) do
    %{
      passive
      | defaults: Map.delete(passive.defaults, guild_id),
        parents: Map.delete(passive.parents, guild_id)
    }
  end

  @doc "Событие сообщества меняет умолчание или родителей — запомнить."
  @spec learn(t(), non_neg_integer(), term()) :: t()
  def learn(passive, guild_id, {:guild_updated, guild}),
    do: put_in(passive.defaults[guild_id], guild.default_notification_level)

  def learn(passive, guild_id, {kind, channel})
      when kind in [:channel_created, :channel_shown, :channel_updated],
      do: parent(passive, guild_id, channel.id, channel.parent_id)

  def learn(passive, guild_id, {:channel_deleted, channel_id}),
    do: parent(passive, guild_id, channel_id, :gone)

  def learn(passive, guild_id, {:thread_created, view, _newly}),
    do: parent(passive, guild_id, view.thread.id, view.thread.parent_id)

  def learn(passive, guild_id, {:thread_updated, view}),
    do: parent(passive, guild_id, view.thread.id, view.thread.parent_id)

  def learn(passive, guild_id, {:thread_deleted, thread}),
    do: parent(passive, guild_id, thread.id, :gone)

  def learn(passive, _guild_id, _event), do: passive

  defp parent(passive, guild_id, id, parent_id) do
    case Map.fetch(passive.parents, guild_id) do
      {:ok, parents} when parent_id == :gone ->
        put_in(passive.parents[guild_id], Map.delete(parents, id))

      {:ok, parents} ->
        put_in(passive.parents[guild_id], Map.put(parents, id, parent_id))

      :error ->
        passive
    end
  end

  @doc """
  Событие сообщества — целиком (`:full`) или головой канала (`{:head, channel_id}`). Не о
  сообщениях (структура, участники, ветки) — всегда целиком.
  """
  @spec classify(t(), non_neg_integer(), term(), non_neg_integer()) ::
          :full | {:head, non_neg_integer()}
  def classify(%{on: false}, _guild_id, _event, _user_id), do: :full

  def classify(passive, guild_id, {kind, message, _pts, _people}, user_id)
      when kind in [:message_created, :message_updated] do
    if mentions?(message, user_id),
      do: :full,
      else: by_channel(passive, guild_id, message.channel_id)
  end

  def classify(passive, guild_id, {:messages_deleted, channel_id, _ids, _pts}, _user_id),
    do: by_channel(passive, guild_id, channel_id)

  def classify(passive, guild_id, {kind, %{channel_id: channel_id}}, _user_id)
      when kind in [:reaction_updated, :reactions_cleared, :pin_updated],
      do: by_channel(passive, guild_id, channel_id)

  def classify(_passive, _guild_id, _event, _user_id), do: :full

  # Роль — с запасом: любая упомянутая (Р367).
  defp mentions?(message, user_id) do
    message.mention_everyone or message.mention_role_ids != [] or
      user_id in message.mention_user_ids
  end

  defp by_channel(passive, guild_id, channel_id) do
    if MapSet.member?(passive.channels, channel_id) or
         all_messages?(passive, guild_id, channel_id),
       do: :full,
       else: {:head, channel_id}
  end

  @doc "«Все сообщения» выбраны явно (Р373)."
  @spec all_messages?(t(), non_neg_integer(), non_neg_integer()) :: boolean()
  def all_messages?(passive, guild_id, channel_id) do
    parents = Map.get(passive.parents, guild_id, %{})
    chain = chain(parents, channel_id, 3)

    levels =
      Enum.map(chain, &Map.get(passive.levels, {guild_id, &1})) ++
        [Map.get(passive.levels, {guild_id, nil}), Map.get(passive.defaults, guild_id)]

    Enum.find(levels, &(&1 not in [nil, :inherit])) == :all
  end

  # Ветка → канал → категория.
  defp chain(_parents, nil, _depth), do: []
  defp chain(_parents, _id, 0), do: []
  defp chain(parents, id, depth), do: [id | chain(parents, Map.get(parents, id), depth - 1)]

  @doc "«Печатает…» — только каналов в фокусе."
  @spec typing?(t(), non_neg_integer()) :: boolean()
  def typing?(%{on: false}, _channel_id), do: true
  def typing?(passive, channel_id), do: MapSet.member?(passive.channels, channel_id)

  @doc "Счётчики сообщества — только открытого."
  @spec counts?(t(), non_neg_integer()) :: boolean()
  def counts?(%{on: false}, _guild_id), do: true
  def counts?(passive, guild_id), do: guild_id == passive.guild_id

  @doc "Голос сообщества — открытого и того, где голос самого получателя (`own`)."
  @spec voice?(t(), non_neg_integer(), MapSet.t()) :: boolean()
  def voice?(%{on: false}, _guild_id, _own), do: true

  def voice?(passive, guild_id, own),
    do: guild_id == passive.guild_id or MapSet.member?(own, guild_id)
end
