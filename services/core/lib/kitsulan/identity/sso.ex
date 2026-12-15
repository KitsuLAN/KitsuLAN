defmodule Kitsulan.Identity.Sso do
  @moduledoc """
  Р402. Вход по ранее подтверждённой привязке. Браузер получает только код.
  Для выдачи сессии нужен также независимый секрет начавшего вход клиента.
  """
  import Ecto.Query
  alias Kitsulan.{Error, Identity, Repo, Secret}
  alias Kitsulan.Identity.{Email, LoginFactors, OAuth, Passkeys, SecondFactor, User}

  defp denied,
    do:
      Error.invalid(
        "code",
        "Вход не подтверждён. Проверьте код и разрешение привязки или начните заново"
      )

  defp allowed?(id, stamp) do
    case OAuth.find(id) do
      %{login: true} = p -> OAuth.provider_key(p) == stamp
      _ -> false
    end
  end

  def list(uid) do
    Repo.all(
      from c in "profile_connections",
        where: c.user_id == ^uid and c.provider != "domain",
        order_by: c.sort_order,
        select: map(c, [:id, :name, :provider, :can_login, :provider_key])
    )
    |> Enum.flat_map(fn c ->
      available = allowed?(c.provider, c.provider_key)

      if c.can_login or match?(%{login: true}, OAuth.find(c.provider)) do
        [
          %{
            id: c.id,
            provider_id: c.provider,
            name: c.name,
            enabled: c.can_login,
            available: available
          }
        ]
      else
        []
      end
    end)
  end

  def set(uid, r) do
    with true <- r.id in 1..9_223_372_036_854_775_807,
         :ok <- Identity.confirm(uid, r.password),
         :ok <- second_factor(uid, r.totp) do
      Repo.transaction(fn ->
        q =
          from c in "profile_connections",
            where: c.id == ^r.id and c.user_id == ^uid and c.provider != "domain"

        case Repo.one(from c in q, lock: "FOR UPDATE", select: {c.provider, c.provider_key}) do
          {id, stamp} ->
            if r.enabled and not allowed?(id, stamp), do: Repo.rollback(denied())
            Repo.update_all(q, set: [can_login: r.enabled])
            Repo.delete_all(from l in "sso_logins", where: l.connection_id == ^r.id)
            :ok

          _ ->
            Repo.rollback(denied())
        end
      end)
    else
      {:error, %Error{}} = error -> error
      _ -> {:error, denied()}
    end
  end

  def start(id) do
    case OAuth.find(id) do
      %{login: true} = p ->
        secret = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
        {:ok, %{secret: secret, authorize_url: OAuth.login_ticket(p, Secret.hash(secret))}}

      _ ->
        {:error, denied()}
    end
  end

  # Код выдаётся только после проверки у провайдера. Повторный callback
  # не может записать другой аккаунт для того же секрета.
  def issue(%{login: true, hash: hash, expires: expires}, account) do
    with true <-
           expires > System.system_time(:second) and
             allowed?(account.provider, account.provider_key),
         id when is_integer(id) <-
           Repo.one(
             from c in "profile_connections",
               join: u in User,
               on: u.id == c.user_id,
               where:
                 c.provider == ^account.provider and c.subject == ^account.subject and
                   c.provider_key == ^account.provider_key and c.can_login == true and
                   is_nil(u.deactivated_at) and is_nil(u.deleted_at),
               select: c.id
           ) do
      code = Secret.code()

      row = %{
        secret_hash: hash,
        connection_id: id,
        code_hash: Secret.code_hash(code),
        expires_at: DateTime.from_unix!(expires)
      }

      case Repo.insert_all("sso_logins", [row], on_conflict: :nothing) do
        {1, _} -> {:ok, code}
        _ -> :error
      end
    else
      _ -> :error
    end
  end

  defp active(r) do
    now = DateTime.utc_now()

    from l in "sso_logins",
      where:
        l.secret_hash == ^Secret.hash(r.secret) and l.code_hash == ^Secret.code_hash(r.code) and
          l.expires_at > ^now
  end

  defp authorized(r) do
    Repo.one(
      from l in active(r),
        join: c in "profile_connections",
        on: c.id == l.connection_id,
        join: u in User,
        on: u.id == c.user_id,
        where: c.can_login == true and is_nil(u.deactivated_at) and is_nil(u.deleted_at),
        select: {u.id, c.provider, c.provider_key}
    )
  end

  defp second_factor(uid, code) do
    case SecondFactor.credential(uid) do
      nil -> :ok
      _ when code == "" -> :totp
      credential -> SecondFactor.check_code(credential, code)
    end
  end

  defp login_factor(uid, r, assertion) do
    binding = Secret.hash("sso:" <> r.secret)
    totp = SecondFactor.enabled?(uid)
    passkey = LoginFactors.passkey?(uid)

    cond do
      not (totp or passkey) ->
        :ok

      r.totp == "" and is_nil(assertion) ->
        options =
          with true <- passkey, {:ok, opts} <- Passkeys.factor_options(uid, binding) do
            opts
          else
            _ -> nil
          end

        {:factor, %{totp_required: totp, backup_allowed: true, passkey_options: options}}

      true ->
        LoginFactors.verify(uid, r.totp, assertion, binding)
    end
  end

  def finish(r, device, assertion) do
    with true <- byte_size(r.secret) == 43 and byte_size(r.code) in 10..32,
         {uid, id, stamp} <- authorized(r),
         true <- allowed?(id, stamp),
         :ok <- Email.check_ip(uid, device.remote_ip, r.email_code),
         :ok <- login_factor(uid, r, assertion),
         {:ok, {user, session}} <- redeem(r, uid, device) do
      Identity.announce_login(session, device)
      {:ok, %{user: user, session: session}}
    else
      :required -> {:ok, %{email_code_required: true}}
      {:factor, step} -> {:ok, step}
      _ -> {:error, denied()}
    end
  end

  defp redeem(r, uid, device) do
    Repo.transaction(fn ->
      user =
        Repo.one(
          from u in User,
            where: u.id == ^uid and is_nil(u.deactivated_at) and is_nil(u.deleted_at),
            lock: "FOR UPDATE"
        )

      unless user, do: Repo.rollback(denied())

      # Отзыв разрешения удаляет все коды для этой привязки.
      if Repo.update_all(active(r), set: [code_hash: nil]) != {1, nil},
        do: Repo.rollback(denied())

      {user, Identity.create_session(Repo, uid, device)}
    end)
  end

  def sweep do
    now = DateTime.utc_now()
    {count, _} = Repo.delete_all(from l in "sso_logins", where: l.expires_at <= ^now)
    count
  end
end
