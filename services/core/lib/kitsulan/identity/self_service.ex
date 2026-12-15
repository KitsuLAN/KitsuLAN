defmodule Kitsulan.Identity.SelfService do
  @moduledoc "Р403. Добровольное отключение независимо от блокировки администратором."
  import Ecto.Query
  alias Kitsulan.{Error, Identity, Repo, Secret}
  alias Kitsulan.Identity.{Deletion, Device, SecondFactor, User}

  def confirm(uid, r) do
    with :ok <- Identity.confirm(uid, r.password) do
      case SecondFactor.credential(uid) do
        nil ->
          :ok

        credential ->
          case SecondFactor.check_code(credential, r.totp) do
            :ok -> :ok
            _ -> {:error, Error.invalid("totp", "Проверьте код второго фактора")}
          end
      end
    end
  end

  def disable(uid, r) do
    with :ok <- confirm(uid, r),
         {:ok, ids} <-
           Repo.transaction(fn ->
             # Два администратора не могут одновременно оставить инстанс без управления.
             Repo.query!(
               "SELECT id FROM users WHERE id=$1 OR (flags & 4) <> 0 ORDER BY id FOR UPDATE",
               [uid]
             )

             user = Repo.get!(User, uid)

             cond do
               user.deactivated_at || user.deleted_at || user.deletion_at || user.self_disabled_at ->
                 Repo.rollback(Error.new(:failed_precondition, "Аккаунт недоступен"))

               Deletion.owned_guild_ids(uid) != [] ->
                 Repo.rollback(
                   Error.new(:failed_precondition, "Передайте владение сообществами",
                     reason: :owns_guilds
                   )
                 )

               Deletion.not_last_admin(user) != :ok ->
                 Repo.rollback(
                   Error.new(:failed_precondition, "Назначьте другого администратора",
                     reason: :last_admin
                   )
                 )

               true ->
                 Repo.update_all(from(u in User, where: u.id == ^uid),
                   set: [self_disabled_at: DateTime.utc_now()]
                 )

                 Repo.delete_all(
                   from l in "sso_logins",
                     where:
                       l.connection_id in subquery(
                         from c in "profile_connections", where: c.user_id == ^uid, select: c.id
                       )
                 )

                 Identity.revoke_sessions(uid)
             end
           end) do
      Identity.user_changed(uid)
      Identity.notify_revoked(ids)
      Deletion.leave_voice(uid)
      :ok
    end
  end

  def reactivate(ticket, ip) do
    denied = Error.invalid("ticket", "Начните вход заново")
    hash = Secret.hash(ticket)

    with uid when is_integer(uid) <-
           Repo.one(
             from d in Device,
               where: d.token_hash == ^hash and not is_nil(d.reactivation_until),
               select: d.user_id
           ),
         {:ok, session} <-
           Repo.transaction(fn ->
             user =
               Repo.one(
                 from u in User,
                   where:
                     u.id == ^uid and is_nil(u.deactivated_at) and is_nil(u.deleted_at) and
                       is_nil(u.deletion_at) and not is_nil(u.self_disabled_at),
                   lock: "FOR UPDATE"
               )

             unless user, do: Repo.rollback(denied)
             now = DateTime.utc_now()

             d =
               Repo.one(
                 from d in Device,
                   where:
                     d.user_id == ^uid and d.token_hash == ^hash and d.reactivation_until > ^now and
                       is_nil(d.revoked_at),
                   lock: "FOR UPDATE"
               )

             unless d, do: Repo.rollback(denied)

             Repo.update_all(
               from(p in Device,
                 where: p.user_id == ^uid and p.id != ^d.id and is_nil(p.revoked_at)
               ),
               set: [revoked_at: now]
             )

             Repo.update_all(from(u in User, where: u.id == ^uid),
               set: [self_disabled_at: nil, last_active_at: now]
             )

             token = Secret.token()

             device =
               Repo.update!(
                 Ecto.Changeset.change(d,
                   token_hash: Secret.hash(token),
                   reactivation_until: nil,
                   last_seen_at: now
                 )
               )

             %{device: device, token: token}
           end) do
      Identity.user_changed(uid)
      Identity.announce_login(session, %{remote_ip: ip})
      {:ok, session}
    else
      _ -> {:error, denied}
    end
  end
end
