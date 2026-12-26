defmodule Kitsulan.DeveloperApplications do
  @moduledoc "Р412. Реестр приложений. Регистрация сама по себе не даёт прав на данные."
  import Ecto.Query
  alias Kitsulan.{Error, Identity, Instance, Repo, Snowflake}
  alias Kitsulan.Identity.User

  @limit 25

  def list(user) do
    %{
      items: metadata(user.id),
      allowed: allowed?(user),
      limit: @limit
    }
  end

  def metadata(uid), do: Repo.all(from a in owned(uid), order_by: a.id)

  defp owned(uid) do
    from a in "developer_applications",
      where: a.user_id == ^uid,
      select: %{id: a.id, name: a.name}
  end

  defp allowed?(user), do: Identity.admin?(user) or Instance.settings().allow_user_applications

  # При записи читаем актуальное разрешение даже до сброса кеша на этом узле.
  defp registration_open? do
    Repo.one(
      from s in Instance.Settings,
        where: s.id == 1,
        select: s.allow_user_applications,
        lock: "FOR SHARE"
    ) == true
  end

  def create(uid, raw) do
    with {:ok, name} <- name(raw) do
      Repo.transaction(fn ->
        user =
          Repo.one(
            from u in User,
              where:
                u.id == ^uid and is_nil(u.deleted_at) and
                  is_nil(u.deletion_at) and is_nil(u.deactivated_at) and
                  is_nil(u.self_disabled_at),
              lock: "FOR UPDATE"
          )

        unless user && (Identity.admin?(user) or registration_open?()),
          do: Repo.rollback(Error.new(:permission_denied, "Создание приложений запрещено"))

        if Repo.aggregate(exclude(owned(uid), :select), :count) >= @limit,
          do:
            Repo.rollback(
              Error.new(:limit_exceeded, "Достигнут лимит приложений", reason: :application_limit)
            )

        app = %{id: Snowflake.next_id(), name: name}
        Repo.insert_all("developer_applications", [Map.put(app, :user_id, uid)])
        app
      end)
    end
  end

  def rename(uid, id, raw) when id <= 9_223_372_036_854_775_807 do
    with {:ok, name} <- name(raw) do
      from(a in owned(uid), where: a.id == ^id) |> Repo.update_all(set: [name: name]) |> result()
    end
  end

  def rename(_, _, _), do: result({0, nil})

  def delete(uid, id) when id <= 9_223_372_036_854_775_807 do
    result =
      Repo.transaction(fn ->
        app = Repo.one(from a in owned(uid), where: a.id == ^id, lock: "FOR UPDATE")
        unless app, do: Repo.rollback(Error.new(:not_found, "Приложение не найдено"))
        retired = Kitsulan.Bots.retire!([id])

        Repo.delete_all(
          from a in "developer_applications", where: a.id == ^id and a.user_id == ^uid
        )

        {app, retired}
      end)

    with {:ok, {app, retired}} <- result do
      Kitsulan.Bots.cleanup_retired(retired)
      {:ok, app}
    end
  end

  def delete(_, _), do: result({0, nil})
  defp result({1, [app]}), do: {:ok, app}
  defp result({0, _}), do: {:error, Error.new(:not_found, "Приложение не найдено")}

  defp name(raw) do
    name = String.trim(raw)

    if String.length(name) in 1..80 and byte_size(name) <= 320 and
         not Regex.match?(~r/[\p{Cc}\p{Zl}\p{Zp}]/u, name),
       do: {:ok, name},
       else: {:error, Error.invalid("name", "Название приложения — от 1 до 80 символов")}
  end
end
