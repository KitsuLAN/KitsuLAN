defmodule Kitsulan.Messages.Mentions do
  @moduledoc """
  Упоминания в тексте сообщения (контракт — `message.v1.Message.content`):
  `<@user_id>`, `<@&role_id>`, `@everyone`. Ядро само выделяет их и
  проверяет: упомянуть можно участника гильдии; роль — если она
  `mentionable` или у автора есть `mention_everyone`; `@everyone` — только
  с `mention_everyone` в канале. Остальное остаётся просто текстом.
  """

  alias Kitsulan.Guilds.{Permissions, State}

  @user ~r/<@(\d{1,20})>/
  @role ~r/<@&(\d{1,20})>/
  @everyone ~r/(?:^|[^\w])@everyone(?:$|[^\w])/u
  @max_mentions 100

  @type t :: %{user_ids: [non_neg_integer()], role_ids: [non_neg_integer()], everyone: boolean()}

  def group(content, members), do: ids(@user, content) |> Enum.filter(&Map.has_key?(members, &1))

  @spec parse(String.t(), State.t(), non_neg_integer(), non_neg_integer()) :: t()
  def parse(content, %State{} = state, author_id, channel_id) do
    mask = Permissions.in_channel(state, author_id, channel_id)
    may_mention_everyone = Permissions.has?(mask, :mention_everyone)

    %{
      user_ids: ids(@user, content) |> Enum.filter(&Map.has_key?(state.members, &1)),
      role_ids:
        ids(@role, content)
        |> Enum.filter(fn id ->
          role = state.roles[id]
          role != nil and id != state.guild.id and (role.mentionable or may_mention_everyone)
        end),
      everyone: may_mention_everyone and Regex.match?(@everyone, content)
    }
  end

  # В отличие от явного <@id> в тексте адресат ответа известен только ядру.
  def include_reply(mentions, state, actor, channel_id, %{
        mention_reply_author: true,
        reply_to_id: id
      })
      when is_integer(id) and id > 0 do
    with true <- length(mentions.user_ids) < @max_mentions,
         {:ok, first} <- Kitsulan.Messages.History.in_channel(state, actor, channel_id),
         :ok <- Kitsulan.Messages.History.check(first, id),
         target when is_integer(target) <- Kitsulan.Messages.Store.reply_author(channel_id, id),
         true <- target != actor and Map.has_key?(state.members, target),
         false <- target in mentions.user_ids do
      %{mentions | user_ids: [target | mentions.user_ids]}
    else
      _ -> mentions
    end
  end

  def include_reply(mentions, _, _, _, _), do: mentions

  @doc """
  Кого упомянули на деле: участники, их роли, @everyone; видят канал; кроме
  автора. Отключившему @everyone или упоминания ролей (Р45) они не в счёт;
  прямое упоминание — всегда. В ветке (Р360), как у Fluxer, @everyone и роли
  зовут только её участников, прямое упоминание — любого, кто её видит.
  """
  @spec recipients(t(), State.t(), non_neg_integer(), non_neg_integer()) :: [non_neg_integer()]
  def recipients(mentions, %State{} = state, author_id, channel_id) do
    role_ids = MapSet.new(mentions.role_ids)
    direct = MapSet.new(mentions.user_ids)

    candidates =
      if mentions.everyone or mentions.role_ids != [],
        do: Map.keys(state.members),
        else: mentions.user_ids

    thread = Map.get(state.threads, channel_id)

    Enum.filter(candidates, fn user_id ->
      user_id != author_id and
        mentioned?(state, user_id, direct, role_ids, mentions.everyone) and
        Permissions.has?(Permissions.in_channel(state, user_id, channel_id), :view_channel) and
        (thread == nil or MapSet.member?(direct, user_id) or
           Kitsulan.Threads.Thread.member?(thread, user_id))
    end)
  end

  defp mentioned?(state, user_id, direct, role_ids, everyone) do
    filter = State.mention_filter(state, user_id)

    MapSet.member?(direct, user_id) or
      (everyone and not filter.everyone) or
      (not filter.roles and
         Enum.any?(state.members[user_id].role_ids, &MapSet.member?(role_ids, &1)))
  end

  defp ids(regex, content) do
    regex
    |> Regex.scan(content, capture: :all_but_first)
    |> Enum.map(fn [id] -> String.to_integer(id) end)
    |> Enum.uniq()
    |> Enum.take(@max_mentions)
  end
end
