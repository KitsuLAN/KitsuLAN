defmodule Kitsulan.Direct.GroupChat do
  @moduledoc """
  Состав читаем под той же блокировкой, что и при добавлении участника.
  В процессе канала не кешируем ни права, ни границу истории.
  """
  import Ecto.Query
  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Direct.Commands
  alias Kitsulan.Messages.{History, Message, Store}

  def joins(user) do
    Repo.all(
      from m in "direct_group_members",
        where: m.user_id == ^user,
        select: {m.channel_id, m.join_id}
    )
    |> Map.new()
  end

  def current?(id, user, join_id) do
    Repo.exists?(
      from m in "direct_group_members",
        where: m.channel_id == ^id and m.user_id == ^user and m.join_id == ^join_id
    )
  end

  def roster(id) do
    Repo.all(
      from m in "direct_group_members",
        where: m.channel_id == ^id,
        select: %{
          channel_id: m.channel_id,
          user_id: m.user_id,
          history_floor: m.history_floor,
          join_id: m.join_id,
          visible: true
        }
    )
    |> Map.new(&{&1.user_id, &1})
  end

  def run(state, command) do
    id = state.channel_id

    case Repo.transaction(fn ->
           Repo.one(
             from g in "direct_groups", where: g.id == ^id, select: g.id, lock: "FOR UPDATE"
           ) || Repo.rollback(missing())

           members = roster(id)

           # Изменение состава уже зафиксировано, а сигнал процессу канала
           # ещё в пути. Не использовать подключение предыдущего вступления.
           if elem(command, 0) in [Kitsulan.Voice, Kitsulan.Direct.Call] and
                Kitsulan.Direct.Call.active?(state) and members != state.voice_joins do
             Repo.rollback(Error.new(:unavailable, "изменился состав звонка, повторите запрос"))
           end

           with :ok <- allow(command, members),
                {:ok, _, _, _} = result <-
                  Kitsulan.Command.apply(command, %{state | participants: members}) do
             result
           else
             {:error, error} -> Repo.rollback(error)
           end
         end) do
      {:ok, result} -> result
      error -> error
    end
  end

  defp missing, do: Error.new(:not_found, "канал не найден")

  defp allow({Kitsulan.Direct.Call, op, [actor | _]}, members)
       when op in [:check_group, :ring, :stop_ringing, :set_region] and is_map_key(members, actor),
       do: :ok

  defp allow({Kitsulan.Voice, op, [Kitsulan.Direct.Voice, actor | _]}, members)
       when op in [
              :put_preview_command,
              :preview_command,
              :call_chain_command,
              :apply_block_command,
              :broadcast_command
            ] and
              is_map_key(members, actor),
       do: :ok

  defp allow({Commands, op, _}, _) when op in [:admin_delete, :apply_embeds, :pin_attachment],
    do: :ok

  defp allow({Commands, op, [actor | args]}, members) when is_map_key(members, actor) do
    first = members[actor].history_floor

    case {op, args} do
      {op, _} when op in [:access, :set_notifications, :clear_reactions] ->
        :ok

      {:send, [%{reply_to_id: id}]} when id in [nil, 0] ->
        :ok

      {:send, [%{reply_to_id: id}]} ->
        History.check(first, id)

      {:delete, [ids]} ->
        if Enum.all?(ids, &(&1 >= first)), do: :ok, else: {:error, missing()}

      {op, [id | _]}
      when op in [
             :edit,
             :delete_attachment,
             :edit_attachment,
             :suppress_embeds,
             :add_reaction,
             :remove_reaction,
             :pin,
             :unpin
           ] ->
        History.check(first, id)

      _ ->
        {:error, missing()}
    end
  end

  defp allow(_, _), do: {:error, missing()}

  def visible({kind, message, pts, people}, member)
      when kind in [:message_created, :message_updated] do
    if message.id >= member.history_floor do
      visible = History.redact(message, member.history_floor)

      people =
        if visible.reply_to_id == message.reply_to_id do
          people
        else
          ids = Store.user_ids([visible], %{})
          %{people | replies: %{}, users: Enum.filter(people.users, &(&1.id in ids))}
        end

      {kind, Message.for_viewer(visible, member.user_id), pts, people}
    end
  end

  def visible({:messages_deleted, id, ids, pts}, member) do
    case Enum.filter(ids, &(&1 >= member.history_floor)) do
      [] -> nil
      ids -> {:messages_deleted, id, ids, pts}
    end
  end

  def visible({_, %{message_id: id}} = event, member) when id >= member.history_floor, do: event
  def visible(_, _), do: nil
end
