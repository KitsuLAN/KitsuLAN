defmodule Kitsulan.Identity.LoginFactors do
  @moduledoc "Р407. Второй шаг после пароля или SSO. Коды восстановления сюда не подходят."
  import Ecto.Query
  alias Kitsulan.{Error, Identity, Repo, Secret}
  alias Kitsulan.Identity.{Passkeys, SecondFactor, User}

  def passkey?(uid), do: Repo.exists?(from u in User, where: u.id == ^uid and u.passkey_mfa)

  def lock(uid),
    do: Repo.one!(from u in User, where: u.id == ^uid, select: u.passkey_mfa, lock: "FOR UPDATE")

  defp codes(uid), do: from(c in "mfa_backup_codes", where: c.user_id == ^uid)

  defp digest(code),
    do: Secret.mac("mfa-backup.v1", String.upcase(code) |> String.replace(~r/[\s-]/u, ""))

  # Вызывается под блокировкой пользователя. Показываем набор ровно один раз.
  def replace(uid) do
    Repo.delete_all(codes(uid))

    values =
      for _ <- 1..10 do
        :crypto.strong_rand_bytes(10)
        |> Base.encode32(padding: false)
        |> String.codepoints()
        |> Enum.chunk_every(4)
        |> Enum.map_join("-", &Enum.join/1)
      end

    Repo.insert_all("mfa_backup_codes", Enum.map(values, &%{user_id: uid, digest: digest(&1)}))
    values
  end

  def regenerate(uid) do
    Repo.transaction(fn ->
      unless lock(uid) or SecondFactor.enabled?(uid),
        do: Repo.rollback(Error.invalid("code", "Сначала включите второй фактор"))

      replace(uid)
    end)
  end

  def set(uid, enabled) do
    result =
      Repo.transaction(fn ->
        current = lock(uid)

        cond do
          current == enabled ->
            []

          enabled ->
            unless Passkeys.available?() and Passkeys.list(uid) != [],
              do:
                Repo.rollback(
                  Error.new(:failed_precondition, "Сначала добавьте ключ доступа",
                    reason: :no_passkeys
                  )
                )

            set_preference(uid, true)
            replace(uid)

          true ->
            remove_passkey(uid)
            []
        end
      end)

    if match?({:ok, _}, result), do: Identity.announce_security(uid)
    result
  end

  defp set_preference(uid, enabled) do
    Repo.update_all(from(u in User, where: u.id == ^uid), set: [passkey_mfa: enabled])
  end

  def remove_passkey(uid) do
    set_preference(uid, false)
    unless SecondFactor.enabled?(uid), do: Repo.delete_all(codes(uid))
  end

  def remove_totp(uid) do
    unless passkey?(uid), do: Repo.delete_all(codes(uid))
  end

  def verify(uid, code, nil, _) do
    totp = SecondFactor.credential(uid)

    cond do
      is_nil(totp) and not passkey?(uid) ->
        :error

      byte_size(code) in 16..64 and
          Repo.delete_all(from c in codes(uid), where: c.digest == ^digest(code)) == {1, nil} ->
        :ok

      totp != nil ->
        SecondFactor.check_code(totp, code)

      true ->
        {:error, :wrong_code}
    end
  end

  def verify(uid, "", assertion, binding) do
    if passkey?(uid), do: Passkeys.verify_factor(uid, assertion, binding), else: :error
  end

  def verify(_, _, _, _), do: :error
end
