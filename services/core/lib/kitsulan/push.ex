defmodule Kitsulan.Push do
  @moduledoc "Р404. Одна закрытая подписка на устройство. Отзыв устройства удаляет и очередь."
  import Ecto.Query
  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Identity.Device
  alias Kitsulan.Push.Web

  defp subscription(did), do: from(s in "web_push_subscriptions", where: s.device_id == ^did)

  def status(did) do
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
      endpoint_digest: digest,
      application_server_key: if(cfg, do: cfg.public, else: ""),
      subscribed: row != nil,
      preview: (row && row.preview) || false
    }
  end

  def set(did, %{enabled: false}) do
    Repo.delete_all(subscription(did))
    :ok
  end

  def set(did, r) do
    error = Error.invalid("endpoint", "Проверьте подписку браузера и ключ сервера")

    with %{public: key} = cfg <- Web.config(),
         true <- r.application_server_key == key and byte_size(r.auth) == 16,
         origin when is_binary(origin) <- Web.origin(r.endpoint),
         true <- Web.valid_key?(r.p256dh) do
      row = %{
        device_id: did,
        fingerprint: Web.fingerprint(cfg, r.endpoint),
        preview: r.preview,
        sealed: Web.seal(cfg, did, r.p256dh <> r.auth <> r.endpoint)
      }

      case Repo.transaction(fn ->
             unless Repo.one(
                      from d in Device,
                        where:
                          d.id == ^did and is_nil(d.revoked_at) and is_nil(d.reactivation_until),
                        lock: "FOR UPDATE",
                        select: d.id
                    ),
                    do: Repo.rollback(error)

             Repo.delete_all(subscription(did))

             if Repo.insert_all("web_push_subscriptions", [row], on_conflict: :nothing) !=
                  {1, nil},
                do: Repo.rollback(error)
           end) do
        {:ok, _} -> :ok
        other -> other
      end
    else
      _ -> {:error, error}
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
