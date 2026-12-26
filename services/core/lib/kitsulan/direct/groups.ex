defmodule Kitsulan.Direct.Groups do
  @moduledoc """
  Состав групповых ЛС. Писатели сериализуются строкой группы. В шлюз
  уходит только сигнал перечитать доступное, включая после исключения.
  """
  import Ecto.Query
  alias Kitsulan.{Error, Repo, Snowflake}
  alias Kitsulan.Direct.GroupPolicy
  alias Kitsulan.Identity.User

  @max_id 9_223_372_036_854_775_807

  def list(actor, id \\ nil) do
    query =
      from g in "direct_groups",
        join: me in "direct_group_members",
        on: me.channel_id == g.id and me.user_id == ^actor,
        join: m in "direct_group_members",
        on: m.channel_id == g.id,
        group_by: [g.id, me.join_id, me.history_floor],
        order_by: [desc: g.id],
        select:
          {g.id, g.owner_id, g.name, g.full_history, g.icon_webp,
           fragment("array_agg(? ORDER BY ?)", m.user_id, m.join_id), me.join_id,
           me.history_floor}

    query = if id, do: where(query, [g], g.id == ^id), else: query
    rows = Repo.all(query)

    users =
      rows
      |> Enum.flat_map(&elem(&1, 5))
      |> Enum.uniq()
      |> Kitsulan.Messages.Store.users()
      |> Map.new(&{&1.id, &1})

    Enum.map(rows, fn {channel_id, owner, name, full, icon, ids, join_id, floor} ->
      %{
        channel_id: channel_id,
        owner_id: owner,
        join_id: join_id,
        history_floor: floor,
        name: name,
        full_history: full,
        icon_webp: icon || "",
        members: Enum.map(ids, &Map.fetch!(users, &1))
      }
    end)
  end

  def create(actor, invited) do
    write(actor, fn ->
      check_ids(invited)
      check(GroupPolicy.create(actor, invited))
      active!(invited)
      id = Snowflake.next_id()
      Kitsulan.Messages.Stream.insert!(id, :direct)
      Repo.insert_all("direct_groups", [%{id: id, owner_id: actor}])
      ids = [actor | invited]
      join_group(id, ids, false)
      {id, ids}
    end)
  end

  def change(actor, id, action) do
    write(actor, fn ->
      check_ids([id])

      group =
        Repo.one(
          from g in "direct_groups",
            where: g.id == ^id,
            lock: "FOR UPDATE",
            select: %{owner_id: g.owner_id, full_history: g.full_history}
        )

      members =
        Repo.all(
          from m in "direct_group_members",
            where: m.channel_id == ^id,
            select: %{user_id: m.user_id, join_id: m.join_id}
        )

      ids = Enum.map(members, & &1.user_id)
      unless actor in ids, do: fail(:not_found)
      owner = group.owner_id == actor

      case action do
        {:add_users, %{user_ids: targets}} ->
          check_ids(targets)
          check(GroupPolicy.add(actor, ids, targets))
          active!(targets)
          join_group(id, targets, group.full_history)
          {id, targets ++ ids}

        {:leave, true} ->
          remove(id, members, actor, owner)
          {id, ids}

        _ when not owner ->
          fail(:permission_denied)

        {:remove_user, target} when target != actor ->
          unless target in ids, do: fail(:invalid_argument)
          remove(id, members, target, false)
          {id, ids}

        {:transfer_owner, target} ->
          unless target in ids, do: fail(:invalid_argument)
          update_group(id, owner_id: target)
          {id, ids}

        {:settings, settings} ->
          attrs =
            case settings.icon_webp do
              nil ->
                []

              "" ->
                [icon_webp: nil]

              data when byte_size(data) <= 8192 ->
                unless Kitsulan.BadgeImage.mime(data) == "image/webp", do: fail(:invalid_argument)
                [icon_webp: data]

              _ ->
                fail(:invalid_argument)
            end

          attrs =
            if is_boolean(settings.full_history),
              do: [{:full_history, settings.full_history} | attrs],
              else: attrs

          attrs =
            if settings.name do
              name = String.trim(settings.name)

              if byte_size(name) > 400 or String.contains?(name, ["\0", "\r", "\n"]) or
                   length(String.codepoints(name)) > 100,
                 do: fail(:invalid_argument)

              [{:name, name} | attrs]
            else
              attrs
            end

          if attrs == [], do: fail(:invalid_argument)
          update_group(id, attrs)
          {id, ids}

        _ ->
          fail(:invalid_argument)
      end
    end)
  end

  defp check_ids(ids) do
    unless Enum.all?(ids, &(&1 in 1..@max_id)), do: fail(:invalid_argument)
  end

  defp active!(ids) do
    count =
      Repo.one(
        from u in User,
          where:
            u.id in ^ids and is_nil(u.deleted_at) and is_nil(u.deactivated_at) and
              is_nil(u.self_disabled_at),
          select: count(u.id)
      )

    if count != length(ids), do: fail(:permission_denied)
  end

  # Запись сообщений в группе должна брать ту же блокировку direct_groups.
  # Нижняя граница включительна. Удаление последнего сообщения не уменьшает
  # last_issued_id. До первой записи у группы нет строки channel_states.
  defp join_group(id, users, full) do
    head =
      Repo.one(
        from c in Kitsulan.Messages.ChannelState,
          where: c.channel_id == ^id,
          select: c.last_issued_id
      ) || 0

    floor = GroupPolicy.history_floor(if(full, do: :all, else: :since_join), head + 1)

    for user <- users do
      Kitsulan.Messages.ReadStates.mark_read!(nil, user, id, head)

      Repo.insert_all("direct_group_members", [
        %{channel_id: id, user_id: user, history_floor: floor}
      ])
    end
  end

  defp remove(id, members, user, owner) do
    Repo.delete_all(
      from m in "direct_group_members", where: m.channel_id == ^id and m.user_id == ^user
    )

    # Отзыв внешних пропусков переживает недоступность Kitsunebi.
    Repo.query!(
      "UPDATE swarm_epochs SET epoch=epoch+1, pending=true, attempted_at=NULL WHERE namespace=$1 AND user_id=$2",
      [Kitsulan.Files.namespace(0, id), user]
    )

    Repo.query!(
      "DELETE FROM web_push_jobs j USING devices d WHERE j.device_id=d.id AND d.user_id=$1 AND j.channel_id=$2",
      [user, id]
    )

    if owner do
      case GroupPolicy.successor(Enum.reject(members, &(&1.user_id == user))) do
        nil -> Repo.delete_all(from g in "direct_groups", where: g.id == ^id)
        next -> update_group(id, owner_id: next)
      end
    end
  end

  defp update_group(id, attrs),
    do: Repo.update_all(from(g in "direct_groups", where: g.id == ^id), set: attrs)

  defp write(actor, fun) do
    case Repo.transaction(fn ->
           {id, ids} = fun.()
           {id, ids, List.first(list(actor, id))}
         end) do
      {:ok, {id, ids, view}} ->
        Kitsulan.Direct.Server.group_changed(id)

        for uid <- ids,
            do:
              Phoenix.PubSub.broadcast(
                Kitsulan.PubSub,
                "user:#{uid}",
                {:direct_group_changed, id}
              )

        {:ok, view}

      error ->
        error
    end
  end

  defp check(:ok), do: :ok
  defp check({:error, :denied}), do: fail(:permission_denied)

  defp check({:error, :limit}),
    do: Repo.rollback(Error.new(:limit_exceeded, "Достигнут предел участников группы"))

  defp check({:error, _}), do: fail(:invalid_argument)
  defp fail(code), do: Repo.rollback(Error.new(code, "Не удалось изменить группу"))
end
