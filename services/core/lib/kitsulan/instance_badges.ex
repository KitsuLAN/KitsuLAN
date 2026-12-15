defmodule Kitsulan.InstanceBadges do
  @moduledoc """
  Значки инстанса (Р394). Ручные выдачи и правила для ролей независимы.
  При чтении получаем действующие роли, включая неявную @everyone.
  """
  import Ecto.Query
  alias Kitsulan.{Audit, Repo, Snowflake}
  alias Kitsulan.Guilds.{Guild, Role, Member}
  alias Kitsulan.Identity.User

  def topic, do: "instance:badges"

  defp transaction(fun) do
    result = Repo.transaction(fun)

    case result do
      {:ok, count} when count != 0 ->
        Phoenix.PubSub.broadcast(Kitsulan.PubSub, topic(), :instance_badges_changed)

      _ ->
        :ok
    end

    result
  end

  defp catalog do
    from b in "instance_badges",
      order_by: b.id,
      select: %{id: b.id, name: b.name, description: b.description, image_key: b.image_key}
  end

  def list, do: Repo.all(catalog())

  def image(key) do
    Repo.one(
      from b in "instance_badges", where: b.image_key == ^key, select: {b.mime, b.image}, limit: 1
    )
  end

  def roles do
    Repo.all(
      from r in Role,
        join: g in Guild,
        on: g.id == r.guild_id,
        where: is_nil(g.deleted_at),
        order_by: [g.name, r.position],
        select: {g.name, r.name, r.id}
    )
  end

  def rules do
    Repo.all(
      from link in "instance_badge_roles",
        join: r in Role,
        on: r.id == link.role_id,
        join: g in Guild,
        on: g.id == r.guild_id,
        where: is_nil(g.deleted_at),
        order_by: [g.name, r.name],
        select: {link.badge_id, {g.name, r.name, r.id}}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp manual(user_id),
    do: from(a in "instance_badge_grants", where: a.user_id == ^user_id, select: a.badge_id)

  defp automatic(user_id) do
    memberships = Member.of_user(user_id)

    from m in memberships,
      left_join: mr in "member_roles",
      on: mr.guild_id == m.guild_id and mr.user_id == m.user_id,
      join: link in "instance_badge_roles",
      on: link.role_id == m.guild_id or link.role_id == mr.role_id,
      select: link.badge_id
  end

  def for_user(user_id) do
    Repo.all(
      from b in catalog(),
        where: b.id in subquery(manual(user_id)) or b.id in subquery(automatic(user_id))
    )
  end

  # Нельзя заранее спрятать значок, которого ещё не выдавали. Сохраняем
  # прежний выбор для временно потерянных ролей до следующей выдачи.
  def filter_hidden(user, %{hidden_instance_badges: requested} = changes) do
    active = MapSet.new(for_user(user.id), & &1.id)
    previous = Enum.reject(user.hidden_instance_badges, &MapSet.member?(active, &1))
    granted = Enum.filter(requested, &MapSet.member?(active, &1))

    %{
      changes
      | hidden_instance_badges: Enum.sort(granted ++ Enum.take(previous, 1000 - length(granted)))
    }
  end

  def filter_hidden(_, changes), do: changes

  def assignments(user_id) do
    %{
      manual: MapSet.new(Repo.all(manual(user_id))),
      automatic: MapSet.new(Repo.all(automatic(user_id)))
    }
  end

  def save(actor, id, fields, image) do
    name = String.trim(fields["name"] || "")
    description = String.trim(fields["description"] || "")

    with true <- String.length(name) in 1..64 and String.length(description) <= 256,
         {:ok, asset} <- asset(id, image) do
      attrs = Map.merge(asset, %{name: name, description: description})

      transaction(fn ->
        badge_id = id || Snowflake.next_id()

        if id do
          {count, _} =
            Repo.update_all(from(b in "instance_badges", where: b.id == ^id),
              set: Map.to_list(attrs)
            )

          if count == 0, do: Repo.rollback(:missing)
        else
          Repo.insert_all("instance_badges", [Map.put(attrs, :id, badge_id)])
        end

        log(actor, if(id, do: "edit", else: "create"), badge_id, name)
        badge_id
      end)
    else
      false -> {:error, :text}
      error -> error
    end
  end

  defp asset(id, nil) when is_integer(id), do: {:ok, %{}}

  defp asset(_, data) when is_binary(data) and byte_size(data) <= 262_144 do
    case Kitsulan.BadgeImage.mime(data) do
      nil ->
        {:error, :image}

      mime ->
        {:ok,
         %{
           image: data,
           mime: mime,
           image_key: Base.encode16(:crypto.hash(:sha256, data), case: :lower)
         }}
    end
  end

  defp asset(_, _), do: {:error, :image}

  def delete(_, nil), do: {:error, :missing}

  def delete(actor, id) do
    transaction(fn ->
      name = lock_badge(id)
      Repo.delete_all(from b in "instance_badges", where: b.id == ^id)

      Repo.update_all(from(u in User, where: ^id in u.hidden_instance_badges),
        pull: [hidden_instance_badges: id]
      )

      log(actor, "delete", id, name)
    end)
  end

  defp lock_badge(id) do
    Repo.one(from b in "instance_badges", where: b.id == ^id, select: b.name, lock: "FOR UPDATE") ||
      Repo.rollback(:missing)
  end

  def grant(actor, id, user_id, enabled) do
    change(actor, id, :user, user_id, enabled)
  end

  def rule(actor, id, role_id, enabled) do
    change(actor, id, :role, role_id, enabled)
  end

  defp change(actor, id, type, target, enabled) do
    transaction(fn ->
      name = lock_badge(id)

      {table, key, query, action} =
        case type do
          :user ->
            {"instance_badge_grants", :user_id,
             from(u in User, where: u.id == ^target and is_nil(u.deleted_at)),
             if(enabled, do: "grant", else: "revoke")}

          :role ->
            {"instance_badge_roles", :role_id,
             from(r in Role,
               join: g in Guild,
               on: g.id == r.guild_id,
               where: r.id == ^target and is_nil(g.deleted_at)
             ), if(enabled, do: "bind", else: "unbind")}
        end

      unless Repo.one(from t in query, select: t.id, lock: "FOR SHARE"),
        do: Repo.rollback(:missing)

      {count, _} =
        if enabled do
          Repo.insert_all(table, [%{key => target, badge_id: id}], on_conflict: :nothing)
        else
          Repo.delete_all(from a in table, where: a.badge_id == ^id and field(a, ^key) == ^target)
        end

      if count > 0, do: log(actor, action, id, name, %{to_string(key) => to_string(target)})
      count
    end)
  end

  defp log(actor, action, id, name, options \\ %{}) do
    Audit.instance!(actor, %{
      kind: "badge." <> action,
      target_kind: "badge",
      target_id: id,
      target_name: name,
      options: options
    })
  end
end
