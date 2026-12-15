defmodule Kitsulan.Identity.Connections do
  @moduledoc "Подтверждённые внешние идентификаторы для показа в профиле (Р398)."
  import Ecto.Query
  alias Kitsulan.{Direct, Error, Relationships, Repo, Snowflake}
  alias Kitsulan.Identity.OAuth
  @fields [:id, :provider, :name, :url, :visibility_flags, :sort_order]
  @limit 20
  @domain ~r/\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?\z/
  @max_id 9_223_372_036_854_775_807

  defp owned(uid), do: from(c in "profile_connections", where: c.user_id == ^uid)
  defp challenge(uid), do: from(c in "domain_challenges", where: c.user_id == ^uid)
  defp missing, do: Error.new(:not_found, "привязка не найдена")
  defp token, do: Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

  defp rows(uid),
    do: Repo.all(from c in owned(uid), order_by: [asc: c.sort_order], select: map(c, @fields))

  def list(uid, uid), do: rows(uid)

  def list(uid, viewer) do
    enabled = ["domain" | Enum.map(OAuth.providers(), & &1.id)]
    visible = Enum.filter(rows(uid), &(&1.visibility_flags != 0 and &1.provider in enabled))

    if visible == [] or Relationships.blocked_between?(uid, viewer) do
      []
    else
      flags = Enum.reduce(visible, 0, &Bitwise.bor(&1.visibility_flags, &2))
      friends = Bitwise.band(flags, 2) != 0 and Relationships.Friends.friends?(uid, viewer)
      mutual = Bitwise.band(flags, 4) != 0 and Direct.shared_guild?(uid, viewer)
      allowed = 1 + if(friends, do: 2, else: 0) + if(mutual, do: 4, else: 0)

      visible
      |> Enum.filter(&(Bitwise.band(&1.visibility_flags, allowed) != 0))
      |> Enum.with_index(fn row, index -> %{row | visibility_flags: 0, sort_order: index} end)
    end
  end

  defp locked(uid, fun) do
    Repo.transaction(fn ->
      case Repo.query!(
             "SELECT id FROM users WHERE id=$1 AND deleted_at IS NULL FOR NO KEY UPDATE",
             [uid]
           ) do
        %{num_rows: 1} -> fun.()
        _ -> Repo.rollback(missing())
      end
    end)
  end

  # Другим сессиям нужен только сигнал сбросить кеш профиля. Скрытые
  # привязки и настройки аудитории остаются в событии самого владельца.
  defp visible_order(uid) do
    Repo.all(
      from c in owned(uid),
        where: c.visibility_flags != 0,
        order_by: c.sort_order,
        select: {c.id, c.visibility_flags}
    )
  end

  defp change(uid, fun) do
    result =
      locked(uid, fn ->
        before = visible_order(uid)
        value = fun.()

        # Шлюз отсеивает дубли UserUpdated от общих сообществ по updated_at.
        user =
          if before != visible_order(uid) do
            {1, [updated]} =
              Repo.update_all(from(u in Kitsulan.Identity.User, where: u.id == ^uid, select: u),
                set: [updated_at: DateTime.utc_now()]
              )

            updated
          end

        {value, user}
      end)

    with {:ok, {value, user}} <- result do
      Phoenix.PubSub.broadcast(Kitsulan.PubSub, "user:#{uid}", :connections_changed)
      if user, do: Kitsulan.Profiles.announce(user)
      {:ok, value}
    end
  end

  def begin_domain(uid, input) do
    domain = input |> String.trim() |> String.downcase(:ascii) |> String.replace_suffix(".", "")

    if byte_size(domain) <= 243 and Regex.match?(@domain, domain) do
      locked(uid, fn ->
        capacity!(uid)

        row = %{
          user_id: uid,
          domain: domain,
          token: token(),
          initiation_token: token(),
          expires_at: DateTime.add(DateTime.utc_now(), 1800)
        }

        Repo.insert_all("domain_challenges", [row],
          conflict_target: [:user_id],
          on_conflict: {:replace, [:domain, :token, :initiation_token, :expires_at]}
        )

        Map.take(row, [:domain, :token, :initiation_token])
      end)
    else
      {:error, Error.invalid("identifier", "укажите домен без протокола и пути")}
    end
  end

  defp capacity!(uid) do
    count = Repo.aggregate(owned(uid), :count)
    if count >= @limit, do: Repo.rollback(Error.invalid("identifier", "не больше 20 привязок"))
    count
  end

  defp active(uid, key) do
    now = DateTime.utc_now()
    from c in challenge(uid), where: c.initiation_token == ^key and c.expires_at > ^now
  end

  def verify_domain(uid, key) do
    expired = Error.invalid("initiation_token", "код устарел, начните подтверждение заново")

    with true <- byte_size(key) == 32 and not String.contains?(key, <<0>>),
         %{domain: domain, token: code} <-
           Repo.one(from c in active(uid, key), select: map(c, [:domain, :token])),
         :ok <- verify_txt(domain, code) do
      # За время DNS-запроса код мог истечь или смениться в другой сессии.
      change(uid, fn ->
        if Repo.delete_all(active(uid, key)) != {1, nil}, do: Repo.rollback(expired)

        row = %{
          id: Snowflake.next_id(),
          provider: "domain",
          subject: domain,
          user_id: uid,
          name: domain,
          url: "https://" <> domain,
          visibility_flags: 0,
          sort_order: capacity!(uid)
        }

        case Repo.insert_all("profile_connections", [row], on_conflict: :nothing) do
          {1, _} -> Map.take(row, @fields)
          _ -> Repo.rollback(Error.invalid("identifier", "домен уже привязан"))
        end
      end)
    else
      {:error, _} = error -> error
      _ -> {:error, expired}
    end
  end

  def begin_oauth(uid) do
    locked(uid, fn ->
      capacity!(uid)
      key = token()
      row = %{user_id: uid, token: key, expires_at: DateTime.add(DateTime.utc_now(), 600)}

      Repo.insert_all("oauth_challenges", [row],
        conflict_target: [:user_id],
        on_conflict: {:replace, [:token, :expires_at]}
      )

      key
    end)
  end

  defp active_oauth(uid, key) do
    now = DateTime.utc_now()

    from c in "oauth_challenges",
      where: c.user_id == ^uid and c.token == ^key and c.expires_at > ^now
  end

  def oauth_active?(uid, key), do: Repo.exists?(active_oauth(uid, key))

  def finish_oauth(uid, key, account) do
    change(uid, fn ->
      if Repo.delete_all(active_oauth(uid, key)) != {1, nil}, do: Repo.rollback(missing())

      row =
        Map.merge(account, %{
          user_id: uid,
          id: Snowflake.next_id(),
          visibility_flags: 0,
          sort_order: capacity!(uid)
        })

      case Repo.insert_all("profile_connections", [row], on_conflict: :nothing) do
        {1, _} -> :ok
        _ -> Repo.rollback(Error.invalid("identifier", "аккаунт уже привязан"))
      end
    end)
  end

  defp verify_txt(domain, code) do
    name = "_kitsulan." <> domain <> "."
    opts = Application.get_env(:kitsulan, :connection_dns_options, [])
    records = :inet_res.lookup(String.to_charlist(name), :in, :txt, [retry: 1] ++ opts, 4000)

    if Enum.any?(records, &(IO.iodata_to_binary(&1) == "kitsulan-verification=" <> code)) do
      :ok
    else
      {:error, Error.invalid("token", "нужная TXT-запись пока не найдена")}
    end
  end

  def update(uid, id, flags) when id in 1..@max_id and flags in 0..7 do
    change(uid, fn ->
      case Repo.update_all(from(c in owned(uid), where: c.id == ^id),
             set: [visibility_flags: flags]
           ) do
        {1, _} -> :ok
        _ -> Repo.rollback(missing())
      end
    end)
  end

  def update(_, _, _),
    do: {:error, Error.invalid("visibility_flags", "неверные настройки видимости")}

  def remove(uid, id) when id in 1..@max_id do
    change(uid, fn ->
      if Repo.delete_all(from c in owned(uid), where: c.id == ^id) == {1, nil} do
        save_order(uid, Enum.map(rows(uid), & &1.id))
      end
    end)
  end

  def remove(_, _), do: {:error, missing()}

  def reorder(uid, ids) do
    change(uid, fn ->
      if length(ids) not in 1..@limit or Enum.sort(ids) != Enum.sort(Enum.map(rows(uid), & &1.id)),
        do:
          Repo.rollback(
            Error.invalid("connection_ids", "укажите все свои привязки по одному разу")
          )

      save_order(uid, ids)
    end)
  end

  defp save_order(uid, ids) do
    Enum.with_index(ids, fn id, index ->
      Repo.update_all(from(c in owned(uid), where: c.id == ^id), set: [sort_order: index])
    end)
  end
end
