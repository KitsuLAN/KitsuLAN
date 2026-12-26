defmodule Kitsulan.Identity.Deletion do
  @moduledoc """
  Удаление учётной записи (Р92, Р287) — обезличиванием, а не стиранием.

  **Запрос** (`schedule/2`): человек подтверждает паролем; учётная запись помечается к удалению
  через срок (по умолчанию 14 дней, `:account_deletion_grace_hours`), все сессии гаснут, голос
  обрывается. Нельзя, пока человек владеет сообществами без наследника (сначала передать, удалить
  или назначить наследника, Р288) или он последний администратор инстанса (сначала назначить
  другого). Вход до срока отменяет удаление (`cancel/2` — в создании сессии). К сроку сообщества
  переходят наследникам.

  **Надгробие** (`finalize_due/0` — уборка ядра): строка человека остаётся, переписка у других не
  рвётся. Имя становится `deleted-<id>` — освобождается, а занять такое при регистрации нельзя (в
  именах нет дефиса). Профиль, аватар и баннер, вход (пароль, код из приложения, коды
  восстановления), устройства, настройки, блокировки, прочитанное и ответы мутаций стираются;
  человек выходит из всех сообществ. Сообщения, реакции, личные каналы, приглашения и баны в
  сообществах остаются: автор — «удалённый пользователь» (`USER_FLAG_DELETED`). Стереть и свои
  сообщения — по выбору человека, позже (Р92).

  **Выход из сообществ** — после транзакции надгробия, по сообществу (у каждого свой процесс). Сбой между
  ними не оставит «удалённого пользователя» участником: уборка сверяет (`leave_leftovers/0`) и повторяет
  выход, пока участий не останется.
  """

  import Ecto.Query

  require Logger

  alias Kitsulan.{Audit, Error, Files, Guilds, Identity, Profiles, Repo, Voice}
  alias Kitsulan.Guilds.{Guild, Member}
  alias Kitsulan.Identity.User

  @default_grace_hours 14 * 24
  @deleted_flag Bitwise.bsl(1, 3)

  # Таблицы, где у человека только его личное: при надгробии — прочь.
  @personal [
    "email_challenges",
    "private_emails",
    "domain_challenges",
    "oauth_challenges",
    "profile_connections",
    "oauth_grants",
    "developer_applications",
    "shared_themes",
    "entrance_sounds",
    "entrance_plays",
    "instance_badge_grants",
    "user_notes",
    "message_bookmarks",
    "recent_mentions",
    "credentials",
    "devices",
    "recovery_codes",
    "mfa_backup_codes",
    "idempotency_keys",
    "mutations",
    "notification_settings",
    "user_settings",
    "account_states"
  ]

  @doc "Сколько часов до надгробия после запроса."
  @spec grace_hours() :: pos_integer()
  def grace_hours,
    do: Application.get_env(:kitsulan, :account_deletion_grace_hours, @default_grace_hours)

  @doc "Удалена ли учётная запись (надгробие)."
  @spec deleted?(User.t()) :: boolean()
  def deleted?(%User{deleted_at: deleted_at}), do: deleted_at != nil

  @doc """
  Запросить удаление: `{:ok, когда станет надгробием}`. Подтверждение — пароль или ключ (Ш5.5);
  неверное — PERMISSION_DENIED у поля `password` (`passkey`); свои сообщества —
  `{:error, {:owns_guilds, ids}}`; последний администратор — `{:error, :last_admin}`.
  """
  @spec schedule(User.t(), Identity.proof()) ::
          {:ok, DateTime.t()}
          | {:error, Error.t() | {:owns_guilds, [non_neg_integer()]} | :last_admin}
  def schedule(%User{} = user, proof) do
    with :ok <- Identity.confirm(user.id, proof),
         :ok <- no_owned_guilds(user.id),
         :ok <- not_last_admin(user) do
      at = DateTime.add(DateTime.utc_now(), grace_hours() * 3600, :second)

      Repo.transaction(fn ->
        Repo.update_all(from(u in User, where: u.id == ^user.id), set: [deletion_at: at])

        Audit.instance!({:rpc, user.id}, %{
          kind: "user.delete_requested",
          target_kind: "user",
          target_id: user.id,
          changes: %{"deletion_at" => [nil, DateTime.to_iso8601(at)]}
        })
      end)

      Identity.close_sessions(user.id)
      leave_voice(user.id)
      {:ok, at}
    end
  end

  @doc "Вход до срока отменяет удаление — в транзакции создания сессии."
  @spec cancel(Ecto.Repo.t() | module(), non_neg_integer()) :: :ok
  def cancel(repo, user_id) do
    repo.update_all(
      from(u in User, where: u.id == ^user_id and not is_nil(u.deletion_at)),
      set: [deletion_at: nil]
    )

    :ok
  end

  @doc "Надгробия тем, чей срок вышел (уборка ядра); сколько сделано."
  @spec finalize_due() :: non_neg_integer()
  def finalize_due do
    now = DateTime.utc_now()

    from(u in User,
      where: u.deletion_at <= ^now and is_nil(u.deleted_at),
      select: u.id
    )
    |> Repo.all()
    |> Enum.count(&(finalize(&1) == :ok))
  end

  @doc """
  Сделать надгробие сейчас. Вход отменил удаление — `:cancelled`; человек всё ещё владеет
  сообществом (владение передали ему за время срока) — `:postponed`, следующая уборка попробует
  снова.
  """
  @spec finalize(non_neg_integer()) :: :ok | :cancelled | :postponed
  def finalize(user_id) do
    case Repo.get(User, user_id) do
      %User{deletion_at: nil} ->
        :cancelled

      %User{} = user ->
        # Сообщества — наследникам (Р288); без наследника удаление ждёт.
        for guild_id <- owned_guild_ids(user_id), do: Guilds.inherit(guild_id, :owner_deleted)

        case owned_guild_ids(user_id) do
          [] ->
            result = tombstone(user)
            Identity.user_changed(user_id)
            result

          owned ->
            Logger.warning("удаление #{user_id} отложено: владеет сообществами #{inspect(owned)}")
            :postponed
        end

      nil ->
        :cancelled
    end
  end

  # --- Надгробие ---

  defp tombstone(user) do
    {:ok, {dead, peers, retired}} =
      Repo.transaction(fn ->
        # Дождаться начатого сохранения и закрыть гонку между очисткой и deleted_at.
        Repo.query!("SELECT id FROM users WHERE id=$1 FOR NO KEY UPDATE", [user.id])
        Kitsulan.Messages.SavedMedia.clear!(user.id)

        retired =
          Kitsulan.Bots.retire!(
            Repo.all(
              from a in "developer_applications",
                where: a.user_id == ^user.id,
                select: a.id,
                lock: "FOR UPDATE"
            )
          )

        for table <- @personal,
            do: Repo.delete_all(from(r in table, where: field(r, :user_id) == ^user.id))

        # Короткие ссылки человека (Р340) уходят вместе с ним.
        Repo.delete_all(from(l in "short_links", where: l.author_id == ^user.id))

        # Прочитанное рабочая роль ядра не пишет — функцией базы (Р314).
        Repo.query!("SELECT forget_read_states($1)", [user.id])

        Repo.delete_all(
          from(b in "blocks", where: b.user_id == ^user.id or b.blocked_id == ^user.id)
        )

        Files.release_profile_images!(
          Enum.reject([user.avatar_blake3, user.banner_blake3], &is_nil/1)
        )

        dead =
          user
          |> Ecto.Changeset.change(
            username: "deleted-#{user.id}",
            display_name: "",
            avatar_blake3: nil,
            banner_blake3: nil,
            bio: "",
            pronouns: "",
            mention_flags: 0,
            accent_color: nil,
            timezone: nil,
            timezone_privacy_flags: 0,
            hidden_instance_badges: [],
            hide_admin_badge: false,
            flags: @deleted_flag,
            deletion_at: nil,
            deleted_at: DateTime.utc_now()
          )
          |> Repo.update!()

        Audit.instance!(:server, %{kind: "user.delete", target_kind: "user", target_id: user.id})
        peers = Kitsulan.Relationships.Friends.peers(user.id)

        Repo.delete_all(
          from f in "friendships", where: f.low_id == ^user.id or f.high_id == ^user.id
        )

        {dead, peers, retired}
      end)

    Kitsulan.Bots.cleanup_retired(retired)

    for peer <- peers, do: Kitsulan.Relationships.Friends.announce(peer, user.id)

    # Сначала — всем, кто его видит, пока он ещё в сообществах; потом — выход из них.
    Profiles.announce(dead)
    leave_voice(user.id)
    for guild_id <- Guilds.member_guild_ids(user.id), do: leave(guild_id, user.id)
    :ok
  end

  @doc """
  Сверка участия надгробий (уборка ядра): кто уже надгробие, но всё ещё участник неудалённого
  сообщества, — выходит. Надгробие и выход — разные шаги, и `finalize_due/0` надгробие больше не
  выбирает: без сверки сбой между ними оставил бы «удалённого пользователя» участником навсегда. Повтор
  безвреден. Сколько выходов сделано.
  """
  @spec leave_leftovers() :: non_neg_integer()
  def leave_leftovers do
    from(m in Member,
      join: u in User,
      on: u.id == m.user_id,
      join: g in Guild,
      on: g.id == m.guild_id and is_nil(g.deleted_at),
      where: not is_nil(u.deleted_at),
      select: {m.guild_id, m.user_id}
    )
    |> Repo.all()
    |> Enum.count(fn {guild_id, user_id} -> leave(guild_id, user_id) end)
  end

  defp leave(guild_id, user_id) do
    case Guilds.leave_guild(guild_id, user_id, System.system_time(:millisecond)) do
      {:ok, true} ->
        true

      other ->
        Logger.warning(
          "надгробие #{user_id} не вышло из сообщества #{guild_id}: #{inspect(other)}"
        )

        false
    end
  end

  def leave_voice(user_id) do
    for {place, connection_id} <- Voice.claims(user_id),
        do: Voice.event(place, {:kick, user_id, connection_id})

    :ok
  end

  # --- Проверки ---

  # Сообщества с действующим наследником не мешают: к сроку они перейдут ему (Р288).
  defp no_owned_guilds(user_id) do
    case Kitsulan.Guilds.Heirs.owned_without_heir(user_id) do
      [] -> :ok
      ids -> {:error, {:owns_guilds, ids}}
    end
  end

  def owned_guild_ids(user_id),
    do:
      Repo.all(
        from g in Guild,
          where: g.owner_id == ^user_id and is_nil(g.deleted_at),
          select: g.id,
          order_by: g.id
      )

  # Последний администратор: других действующих — ни одного (удаляемые не в счёт).
  def not_last_admin(user) do
    if Identity.admin?(user) and not other_admins?(user.id),
      do: {:error, :last_admin},
      else: :ok
  end

  defp other_admins?(user_id) do
    admin = Bitwise.bsl(1, 2)

    Repo.exists?(
      from u in User,
        where:
          u.id != ^user_id and fragment("(? & ?) != 0", u.flags, ^admin) and
            is_nil(u.deleted_at) and is_nil(u.deletion_at) and is_nil(u.deactivated_at) and
            is_nil(u.self_disabled_at)
    )
  end
end
