defmodule Kitsulan.Identity.Email do
  @moduledoc "Р401. Закрытая почта. Адрес не попадает в профиль, события, аудит или таблицы заданий."
  import Ecto.Query
  alias Kitsulan.{Error, Identity, Repo}
  alias Kitsulan.Identity.{Credential, Mailer, SecondFactor, User}

  defp derive(label),
    do: :crypto.mac(:hmac, :sha256, Mailer.config().key, "kitsulan-email-v1/" <> label)

  defp mac(label, data),
    do: :crypto.mac(:hmac, :sha256, derive(label), :erlang.term_to_binary(data))

  defp lookup(address), do: mac("lookup", String.downcase(address, :ascii))
  defp ip_key(uid, ip), do: mac("ip", {uid, ip})
  defp invalid, do: Error.invalid("code", "Проверьте данные или запросите новый код")

  defp unavailable,
    do:
      Error.new(
        :unavailable,
        "Почта недоступна. Используйте ключ доступа или код восстановления"
      )

  defp email(uid), do: from(e in "private_emails", where: e.user_id == ^uid)

  defp row(uid),
    do:
      Repo.one(
        from e in email(uid),
          select: map(e, [:lookup, :sealed, :check_ip, :ip_mac, :ip_until, :recovery])
      )

  defp challenges(uid), do: from(c in "email_challenges", where: c.user_id == ^uid)
  defp challenge(uid, kind), do: from(c in challenges(uid), where: c.purpose == ^kind)

  defp seal(uid, address) do
    iv = :crypto.strong_rand_bytes(12)
    # Не раскрываем длину адреса в дампе.
    padded = address <> :binary.copy(<<0>>, 255 - byte_size(address))

    {cipher, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, derive("seal"), iv, padded, <<uid::64>>, true)

    iv <> tag <> cipher
  end

  defp open(uid, %{
         sealed: <<iv::binary-size(12), tag::binary-size(16), cipher::binary>>,
         lookup: key
       }) do
    with data when is_binary(data) <-
           :crypto.crypto_one_time_aead(
             :aes_256_gcm,
             derive("seal"),
             iv,
             cipher,
             <<uid::64>>,
             tag,
             false
           ),
         address = String.trim_trailing(data, <<0>>),
         true <- Mailer.valid?(address) and lookup(address) == key do
      {:ok, address}
    else
      _ -> :error
    end
  end

  # В распределённый счётчик попыток адрес не передаётся.
  def subject(input) do
    if String.contains?(input, "@") do
      if Mailer.enabled?(), do: {:email, lookup(String.trim(input))}, else: :email_disabled
    else
      Identity.Username.normalize(input)
    end
  end

  def user(input) do
    if String.contains?(input, "@") do
      if Mailer.enabled?() and Mailer.valid?(String.trim(input)) do
        key = lookup(String.trim(input))

        Repo.one(
          from e in "private_emails",
            join: u in User,
            on: u.id == e.user_id,
            where: e.lookup == ^key,
            select: u
        )
      end
    else
      Repo.get_by(User, username: Identity.Username.normalize(input))
    end
  end

  def status(uid) do
    case row(uid) do
      nil -> %{linked: false, recovery: false, check_ip: false}
      r -> %{linked: true, recovery: r.recovery, check_ip: r.check_ip}
    end
  end

  defp enqueue(fun) do
    case Task.Supervisor.start_child(Kitsulan.EmailTasks, fn ->
           try do
             fun.()
           catch
             _, _ -> :error
           end
         end) do
      {:ok, _} -> :ok
      _ -> {:error, unavailable()}
    end
  end

  defp issue(uid, kind, binding, address) do
    code = Base.encode32(:crypto.strong_rand_bytes(6), padding: false)
    proof = mac("proof", {uid, kind, binding, code})
    expires = DateTime.add(DateTime.utc_now(), 600)
    row = %{user_id: uid, purpose: kind, proof: proof, expires_at: expires}

    Repo.insert_all("email_challenges", [row],
      conflict_target: [:user_id, :purpose],
      on_conflict: {:replace, [:proof, :expires_at]}
    )

    Mailer.send_code(address, kind, code)
  end

  defp checked(uid, kind, binding, code) do
    now = DateTime.utc_now()
    proof = mac("proof", {uid, kind, binding, String.upcase(String.trim(code), :ascii)})
    from c in challenge(uid, kind), where: c.proof == ^proof and c.expires_at > ^now
  end

  defp consume!(uid, kind, binding, code) do
    if Repo.delete_all(checked(uid, kind, binding, code)) != {1, nil},
      do: Repo.rollback(invalid())
  end

  def begin_change(uid, address, password) do
    with true <- Mailer.enabled?(),
         true <- Mailer.valid?(address),
         :ok <- Identity.confirm(uid, password) do
      enqueue(fn -> issue(uid, "link", address, address) end)
    else
      false -> {:error, Error.invalid("address", "Проверьте адрес и доступность почты")}
      error -> error
    end
  end

  defp mfa(uid, code) do
    case SecondFactor.credential(uid) do
      nil ->
        :ok

      factor ->
        if SecondFactor.check_code(factor, code) == :ok, do: :ok, else: {:error, invalid()}
    end
  end

  def update(uid, r) do
    with true <- Mailer.enabled?() or r.remove,
         :ok <- Identity.confirm(uid, r.password),
         :ok <- mfa(uid, r.totp) do
      Repo.transaction(fn ->
        lock!(uid)

        cond do
          r.remove ->
            Repo.delete_all(email(uid))

          r.address != "" ->
            if not Mailer.valid?(r.address), do: Repo.rollback(invalid())
            consume!(uid, "link", r.address, r.code)
            Repo.delete_all(email(uid))

            entry = %{
              user_id: uid,
              lookup: lookup(r.address),
              sealed: seal(uid, r.address),
              recovery: r.recovery,
              check_ip: r.check_ip
            }

            if Repo.insert_all("private_emails", [entry], on_conflict: :nothing) != {1, nil},
              do: Repo.rollback(invalid())

          true ->
            if Repo.update_all(email(uid),
                 set: [recovery: r.recovery, check_ip: r.check_ip, ip_mac: nil, ip_until: nil]
               ) != {1, nil}, do: Repo.rollback(invalid())
        end

        Repo.delete_all(challenges(uid))
        status(uid)
      end)
    else
      false -> {:error, unavailable()}
      error -> error
    end
  end

  defp lock!(uid) do
    unless Repo.one(
             from u in User,
               where: u.id == ^uid and is_nil(u.deleted_at) and is_nil(u.deactivated_at),
               lock: "FOR UPDATE",
               select: u.id
           ),
           do: Repo.rollback(invalid())
  end

  def request_reset(address) do
    if Mailer.enabled?() and Mailer.valid?(address) do
      enqueue(fn ->
        with %User{id: uid, deactivated_at: nil, deleted_at: nil} <- user(address),
             %{recovery: true} = r <- row(uid),
             {:ok, to} <- open(uid, r),
             true <- lookup(address) == r.lookup,
             %Credential{} = password <- Repo.get_by(Credential, user_id: uid, kind: :password) do
          issue(uid, "reset", {r.lookup, password.secret}, to)
        end
      end)
    else
      :ok
    end
  end

  def reset(r) do
    with true <- Mailer.enabled?() and Mailer.valid?(r.address),
         %User{id: uid, deactivated_at: nil, deleted_at: nil} <- user(r.address),
         %{recovery: true, lookup: key} <- row(uid),
         true <- key == lookup(r.address),
         %Credential{secret: secret} <- Repo.get_by(Credential, user_id: uid, kind: :password),
         true <- Repo.exists?(checked(uid, "reset", {key, secret}, r.code)),
         :ok <- mfa(uid, r.totp) do
      Identity.reset_email_password(uid, r.new_password, fn ->
        lock!(uid)
        unless match?(%{recovery: true, lookup: ^key}, row(uid)), do: Repo.rollback(invalid())

        current =
          Repo.one(
            from c in Credential,
              where: c.user_id == ^uid and c.kind == :password,
              lock: "FOR UPDATE",
              select: c.secret
          )

        consume!(uid, "reset", {key, current}, r.code)
        Repo.delete_all(challenges(uid))
        Repo.update_all(email(uid), set: [ip_mac: nil, ip_until: nil])
      end)
    else
      _ -> {:error, invalid()}
    end
  end

  def check_ip(_, _, code) when not is_binary(code) and not is_nil(code), do: {:error, invalid()}

  def check_ip(uid, ip, code) do
    case row(uid) do
      %{check_ip: true} = r ->
        with true <- Mailer.enabled?() and is_binary(ip) and ip != "",
             {:ok, to} <- open(uid, r) do
          key = ip_key(uid, ip)

          cond do
            r.ip_mac == key and r.ip_until != nil and
                NaiveDateTime.after?(r.ip_until, NaiveDateTime.utc_now()) ->
              :ok

            code == nil ->
              {:error, invalid()}

            code == "" ->
              case Kitsulan.RateLimit.hit_shared({:email_ip, uid}, 2, 60_000) do
                :ok ->
                  with :ok <- enqueue(fn -> issue(uid, "ip", {key, r.lookup}, to) end),
                       do: :required

                _ ->
                  :required
              end

            true ->
              case Repo.transaction(fn ->
                     lock!(uid)
                     consume!(uid, "ip", {key, r.lookup}, code)

                     Repo.update_all(email(uid),
                       set: [ip_mac: key, ip_until: DateTime.add(DateTime.utc_now(), 7, :day)]
                     )
                   end) do
                {:ok, _} -> :ok
                error -> error
              end
          end
        else
          _ -> {:error, unavailable()}
        end

      _ ->
        :ok
    end
  end

  def sweep do
    now = DateTime.utc_now()
    {a, _} = Repo.delete_all(from c in "email_challenges", where: c.expires_at <= ^now)

    {b, _} =
      Repo.update_all(from(e in "private_emails", where: e.ip_until <= ^now),
        set: [ip_mac: nil, ip_until: nil]
      )

    a + b
  end
end
