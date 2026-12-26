defmodule Kitsulan.Messages.History do
  @moduledoc """
  История участника. Право полного чтения не меняется. При его отсутствии
  разрешена только часть истории видимого канала. Как в Fluxer, сравниваем
  время Snowflake, включая все сообщения первой миллисекунды.
  """
  alias Kitsulan.{Error, Snowflake}
  alias Kitsulan.Guilds.{Permissions, Server}
  alias Kitsulan.Messages.Commands
  alias Kitsulan.Threads.Commands, as: Threads

  def floor(0, user, channel) do
    with {:ok, member} <-
           Kitsulan.Direct.Server.run(channel, {Kitsulan.Direct.Commands, :access, [user]}),
         do: {:ok, Map.get(member, :history_floor, 0)}
  end

  def floor(guild, user, channel) do
    Server.run(guild, {Threads, :at, [channel, {__MODULE__, :command, [user, channel]}]})
  end

  def command(state, user, channel) do
    with {:ok, id} <- in_channel(state, user, channel), do: {:ok, id, state, []}
  end

  def in_channel(state, user, channel) do
    with :ok <- Commands.require_channel(state, user, channel, [:view_channel]) do
      case Commands.require_channel(state, user, channel, [:read_history]) do
        :ok ->
          {:ok, 0}

        error ->
          if state.guild.message_history_cutoff_ms > 0 do
            {:ok, boundary(state.guild)}
          else
            error
          end
      end
    end
  end

  def boundary(guild) do
    Snowflake.compose(max(guild.message_history_cutoff_ms, Snowflake.epoch_ms()), 0, 0)
  end

  # Видимость канала уже проверена рассылкой.
  def live_floor(state, user, channel) do
    if state.guild.message_history_cutoff_ms == 0 or
         Permissions.has?(Permissions.in_channel(state, user, channel), :read_history),
       do: 0,
       else: boundary(state.guild)
  end

  def authorize(guild, user, channel, id) do
    with {:ok, first} <- floor(guild, user, channel), do: check(first, id)
  end

  # При продлении адреса известны только канал и хеш. Сначала проверяем
  # таблицу вложений, затем структурированные поля превью и пересылок.
  def file?(ns, channel, first, id, hash) when id < 9_223_372_036_854_775_808 do
    Kitsulan.Repo.query!(
      """
        SELECT 1 FROM message_attachments
        WHERE channel_id=$1 AND namespace=$2 AND message_id >= $3
          AND ($4::bigint=0 OR message_id=$4) AND (blake3=$5 OR thumbnail=$5)
        LIMIT 1
      """,
      [channel, ns, first, id, hash]
    ).rows != [] or
      embedded?(channel, first, id, hash)
  end

  def file?(_, _, _, _, _), do: false

  defp embedded?(channel, first, id, hash) do
    Kitsulan.Repo.query!(
      """
        SELECT 1 FROM messages m
        WHERE channel_id=$1 AND id >= $2 AND ($3::bigint=0 OR id=$3)
          AND (EXISTS (
            SELECT 1 FROM jsonb_array_elements(m.forward->'attachments') a
            WHERE a->>'blake3'=$4 OR a->>'thumbnail'=$4
          ) OR EXISTS (
            SELECT 1 FROM jsonb_array_elements(
              (CASE WHEN m.embeds_suppressed THEN '[]'::jsonb ELSE coalesce(to_jsonb(m.embeds),'[]') END)
              || coalesce(m.forward->'embeds','[]')) e, unnest($5::text[]) k
            WHERE e->k->>'blake3'=$4 OR e->k->>'thumbnail'=$4
          )) LIMIT 1
      """,
      [
        channel,
        first,
        id,
        Base.encode16(hash, case: :lower),
        Kitsulan.Messages.Embeds.image_keys()
      ]
    ).rows != []
  end

  def check(first, id) when is_integer(id) and id >= first, do: :ok
  def check(_, _), do: {:error, Error.new(:not_found, "сообщение не найдено")}

  def redact(%{reply_to_id: id} = message, first) when is_integer(id) and id < first,
    do: %{message | reply_to_id: nil}

  def redact(message, _first), do: message
end
