defmodule Kitsulan.Push do
  @moduledoc "Р404. Одна закрытая подписка на устройство. Отзыв устройства удаляет и очередь."
  import Ecto.Query
  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Identity.Device
  alias Kitsulan.Push.Web

  defp subscription(did), do: from(s in "web_push_subscriptions", where: s.device_id == ^did)

  @levels %{
    NOTIFICATION_PREVIEW_HIDDEN: 1,
    NOTIFICATION_PREVIEW_SENDER: 2,
    NOTIFICATION_PREVIEW_TEXT: 3
  }
  defp invalid_level, do: {:error, Error.invalid("level", "Выберите уровень предпросмотра")}

  def set_level(did, level) when is_map_key(@levels, level) do
    locked(did, fn ->
      Repo.delete_all(challenge(did))
      save_level(did, @levels[level])
      Repo.update_all(subscription(did), set: [preview: @levels[level] == 3])
      :ok
    end)
  end

  def set_level(_, _), do: invalid_level()

  defp save_level(did, level),
    do:
      Repo.update_all(from(d in Device, where: d.id == ^did), set: [notification_preview: level])

  def status(did) do
    level = Repo.one(from d in Device, where: d.id == ^did, select: d.notification_preview) || 1
    cfg = Web.config()
    row = Repo.one(from s in subscription(did), select: map(s, [:preview, :sealed]))

    digest =
      with %{sealed: sealed} <- row,
           %{} <- cfg,
           <<_::binary-size(81), endpoint::binary>> <- Web.open(cfg, did, sealed) do
        :crypto.hash(:sha256, endpoint)
      else
        _ -> ""
      end

    %{
      unified_push_available: cfg != nil and cfg.unified != [],
      endpoint_digest: digest,
      application_server_key: if(cfg, do: cfg.public, else: ""),
      subscribed: row != nil,
      level: Kitsulan.Identity.V1.NotificationPreview.key(level),
      preview: (row && row.preview) || false
    }
  end

  defp challenge(did), do: from(c in "unified_push_challenges", where: c.device_id == ^did)

  def set(did, %{enabled: false}) do
    locked(did, fn ->
      Repo.delete_all(challenge(did))
      Repo.delete_all(subscription(did))
      :ok
    end)
  end

  def set(did, %{level: :NOTIFICATION_PREVIEW_UNSPECIFIED} = r) do
    set(did, %{
      r
      | level: if(r.preview, do: :NOTIFICATION_PREVIEW_TEXT, else: :NOTIFICATION_PREVIEW_HIDDEN)
    })
  end

  def set(did, %{level: level} = r) when is_map_key(@levels, level) do
    with %{public: key} = cfg <- Web.config(),
         true <- r.application_server_key == key and byte_size(r.auth) == 16,
         true <- Web.valid_key?(r.p256dh) do
      register(cfg, did, r)
    else
      _ -> invalid()
    end
  end

  def set(_, _), do: invalid_level()

  defp invalid,
    do: {:error, Error.invalid("endpoint", "Проверьте адрес подписки и ключи Web Push")}

  defp register(cfg, did, %{unified_push: false, challenge: ""} = r) do
    if Web.origin(r.endpoint), do: save(cfg, did, r), else: invalid()
  end

  defp register(cfg, did, %{unified_push: true} = r) do
    case Web.unified_origin(cfg, r.endpoint) do
      nil -> invalid()
      origin when r.challenge == "" -> begin_registration(cfg, did, r, origin)
      _ when byte_size(r.challenge) == 43 -> save(cfg, did, r)
      _ -> invalid()
    end
  end

  defp register(_, _, _), do: invalid()

  # Только хеш случайного кода и всех параметров. Смена адреса, ключей или
  # согласия на предпросмотр требует новой проверки.
  defp digest(did, r, code) do
    :crypto.hash(:sha256, [
      <<did::64, @levels[r.level]>>,
      code,
      r.application_server_key,
      r.p256dh,
      r.auth,
      r.endpoint
    ])
  end

  defp begin_registration(cfg, did, r, origin) do
    code = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    hash = digest(did, r, code)
    row = %{device_id: did, digest: hash, expires: DateTime.add(DateTime.utc_now(), 300, :second)}

    with :ok <-
           locked(did, fn ->
             Repo.insert_all("unified_push_challenges", [row],
               on_conflict: {:replace, [:digest, :expires]},
               conflict_target: [:device_id]
             )

             :ok
           end) do
      # Запрос в сеть за пределами транзакции. Проверка не является сообщением чата.
      payload = Jason.encode!(%{unified_push_challenge: code})

      case Web.post(cfg, origin, r.endpoint, r.p256dh, r.auth, payload) do
        :done ->
          :confirmation_required

        _ ->
          Repo.delete_all(from c in challenge(did), where: c.digest == ^hash)
          {:error, Error.new(:unavailable, "Служба UnifiedPush не приняла проверку")}
      end
    end
  end

  defp save(cfg, did, r) do
    row = %{
      device_id: did,
      fingerprint: Web.fingerprint(cfg, r.endpoint),
      preview: @levels[r.level] == 3,
      sealed: Web.seal(cfg, did, r.p256dh <> r.auth <> r.endpoint)
    }

    locked(did, fn ->
      if r.unified_push do
        hash = digest(did, r, r.challenge)
        now = DateTime.utc_now()

        unless Repo.delete_all(
                 from c in challenge(did), where: c.digest == ^hash and c.expires > ^now
               ) == {1, nil},
               do: Repo.rollback(Error.invalid("challenge", "Повторите проверку UnifiedPush"))
      else
        Repo.delete_all(challenge(did))
      end

      save_level(did, @levels[r.level])
      Repo.delete_all(subscription(did))

      unless Repo.insert_all("web_push_subscriptions", [row], on_conflict: :nothing) == {1, nil},
        do: Repo.rollback(Error.invalid("endpoint", "Адрес подписки уже используется"))

      :ok
    end)
  end

  defp locked(did, fun) do
    case Repo.transaction(fn ->
           unless Repo.one(
                    from d in Device,
                      where:
                        d.id == ^did and is_nil(d.revoked_at) and is_nil(d.reactivation_until),
                      lock: "FOR UPDATE",
                      select: d.id
                  ),
                  do: Repo.rollback(Error.invalid("device", "Сессия недоступна"))

           fun.()
         end) do
      {:ok, :ok} -> :ok
      other -> other
    end
  end

  # Тот же список, что у счётчиков непрочитанного, после отсева блокировок.
  # Новое сообщение заменяет ожидающее в том же канале.
  def enqueue!([], _, _, _), do: :ok

  def enqueue!(users, guild, channel, id) do
    Repo.query!(
      """
        INSERT INTO web_push_jobs(device_id,guild_id,channel_id,message_id,due,expires)
        SELECT d.id,$2,$3,$4,now(),now()+interval '5 minutes'
        FROM devices d JOIN web_push_subscriptions s ON s.device_id=d.id
        WHERE d.user_id=ANY($1) AND d.revoked_at IS NULL
        ORDER BY d.id FOR KEY SHARE OF s
        ON CONFLICT (device_id,channel_id) DO UPDATE SET
          message_id=excluded.message_id,attempts=0,due=excluded.due,expires=excluded.expires
        WHERE web_push_jobs.message_id < excluded.message_id
      """,
      [users, guild, channel, id]
    )

    :ok
  end
end
