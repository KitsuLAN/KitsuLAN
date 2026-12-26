defmodule Kitsulan.Janitor do
  @moduledoc """
  Фоновая уборка раз в час:

  * журнал изменений каналов старше срока инстанса (Р38); горизонт в голове
    потока сдвигается следом — кто отсутствовал дольше, получит
    `ChannelTooLong`;
  * ключи идемпотентности старше 24 часов (transport.md § 1.2) и ответы
    мутаций старше срока журнала (Р89);
  * мягко удалённые сообщества, каналы и ветки (`docs/REVIEW_db.md` § 7.3, Р360) —
    сообщения порциями, каждая своей короткой транзакцией, затем строки;
  * приглашения, истёкшие больше 30 дней назад, устройства, отозванные больше
    30 дней назад, и коды восстановления, использованные больше 30 дней назад
    (§ 2.4);
  * учётные записи, чей срок удаления вышел, — надгробия (Р287,
    `Kitsulan.Identity.Deletion`);
  * просьбы войти с другого устройства после срока (Ш5.5);
  * решённые жалобы после срока хранения инстанса — с файлами снимка (Р365).
  """

  use GenServer

  import Ecto.Query

  require Logger

  alias Kitsulan.Guilds.Expressions
  alias Kitsulan.{Files, Instance, Repo}
  alias Kitsulan.Guilds.{Channel, Guild}
  alias Kitsulan.Identity.{Device, RecoveryCode}
  alias Kitsulan.Messages.Stream

  @interval_ms 60 * 60_000
  @purge_batch 5_000
  @stale_days 30
  # Устройств на человека (Р152).
  @max_devices 100

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Уборка прямо сейчас; возвращает, сколько удалено."
  @spec sweep() :: %{atom() => non_neg_integer()}
  def sweep do
    days = Instance.settings().change_log_days
    changes_before = DateTime.add(DateTime.utc_now(), -days * 86_400, :second)
    keys_before = DateTime.add(DateTime.utc_now(), -86_400, :second)

    changes = drop_changes(changes_before)

    # Ответы мутаций живут столько же, сколько журнал (Р89).
    mutations = Kitsulan.Mutations.drop_before(changes_before)
    {keys, _} = Repo.delete_all(from k in "idempotency_keys", where: k.inserted_at < ^keys_before)

    settings = Instance.settings()

    %{
      changes: changes,
      recent_mentions: Kitsulan.Messages.Inbox.sweep(),
      idempotency_keys: keys,
      mutations: mutations,
      # Устройства без входа дольше срока и сверх ста у человека (Р152), журнал — по сроку (Р149).
      devices: Kitsulan.Identity.expire_devices(settings.device_ttl_days, @max_devices),
      audit_log: Kitsulan.Audit.sweep(),
      # Учётные записи, чей срок удаления вышел, — надгробия (Р287).
      accounts_deleted: Kitsulan.Identity.Deletion.finalize_due(),
      # …и надгробия, не вышедшие из сообществ (сбой после надгробия), — выход.
      accounts_left: Kitsulan.Identity.Deletion.leave_leftovers(),
      # Сообщества отсутствующих и отключённых владельцев — наследникам (Р288).
      guilds_inherited: Kitsulan.Guilds.Heirs.sweep(),
      directory_imports: Kitsulan.Guilds.DirectorySync.expire(),
      # Просьбы войти с другого устройства после срока (Ш5.5).
      oauth_grants: Kitsulan.OAuth.sweep(),
      sso: Kitsulan.Identity.Sso.sweep(),
      email: Kitsulan.Identity.Email.sweep(),
      login_handoffs: Kitsulan.Identity.Handoff.sweep(),
      # …и вызовы ключей (Ш5.5), и просьбы ответа ключа через ядро (Р334).
      passkey_challenges: Kitsulan.Identity.Passkeys.sweep(),
      passkey_relays: Kitsulan.Identity.PasskeyRelays.sweep(),
      # Короткие ссылки на чужие сайты после срока (Р340).
      bot_uploads: Kitsulan.BotUploads.sweep(),
      webhook_receipts: Kitsulan.Webhooks.sweep(),
      short_links: Kitsulan.ShortLinks.sweep(),
      # Решённые жалобы после срока хранения — с файлами снимка (Р365).
      reports: Kitsulan.Reports.Review.sweep()
    }
    |> Map.merge(purge_deleted())
    |> Map.merge(drop_stale())
  end

  # Журнал старше срока и горизонт головы потока — одним запросом: голова
  # помнит, после какого pts журнал ещё даёт разницу.
  defp drop_changes(before) do
    # Функцией базы `trim_channel_changes`: журнал и головы потока рабочая роль не пишет (Р314).
    %{rows: [[count]]} = Repo.query!("SELECT trim_channel_changes($1)", [before])
    count
  end

  @doc """
  Стирает мягко удалённое: сообщения удалённых каналов и всех каналов
  удалённых сообществ — порциями по #{@purge_batch}; затем потоки (каскад
  уносит канал сообщества, голову потока, журнал, прочитанное, настройки,
  права); затем сообщества (каскад — участники, роли, баны, инвайты), а их
  значки — в очередь снятия ссылок (Р282).
  """
  @spec purge_deleted() :: %{atom() => non_neg_integer()}
  def purge_deleted do
    channel_ids =
      Repo.all(
        from c in Channel,
          left_join: g in Guild,
          on: g.id == c.guild_id,
          where: not is_nil(c.deleted_at) or not is_nil(g.deleted_at),
          select: c.id
      )

    # Ветки (Р360) удалённых, удалённых каналов и сообществ — тем же путём: их потоки уходят с
    # сообщениями, строка ветки — каскадом от потока.
    thread_ids =
      Repo.all(
        from t in Kitsulan.Threads.Thread,
          join: c in Channel,
          on: c.id == t.parent_id,
          left_join: g in Guild,
          on: g.id == t.guild_id,
          where: not is_nil(t.deleted_at) or not is_nil(c.deleted_at) or not is_nil(g.deleted_at),
          select: t.id
      )

    channel_ids = thread_ids ++ channel_ids

    messages = Enum.reduce(channel_ids, 0, &(purge_messages(&1) + &2))
    {channels, _} = Repo.delete_all(from s in Stream, where: s.id in ^channel_ids)

    {:ok, guilds} =
      Repo.transaction(fn ->
        # Картинки стёртых сообществ (Р282, Р289) и их эмодзи (Р292; строки уходят каскадом) — в
        # очередь снятия ссылок.
        (Expressions.purged_images(Kitsulan.Guilds.Emoji) ++
           Expressions.purged_images(Kitsulan.Guilds.Sticker) ++ purged_role_icons())
        |> Files.release_profile_images!()

        {guilds, images} =
          Repo.delete_all(
            from g in Guild,
              where: not is_nil(g.deleted_at),
              select: map(g, ^Kitsulan.Guilds.Images.fields())
          )

        images
        |> Enum.flat_map(&Map.values/1)
        |> Enum.reject(&is_nil/1)
        |> Files.release_profile_images!()

        guilds
      end)

    %{deleted_messages: messages, deleted_channels: channels, deleted_guilds: guilds}
  end

  # Значки ролей стёртых сообществ (Р292); роли уходят каскадом.
  defp purged_role_icons do
    Repo.all(
      from r in Kitsulan.Guilds.Role,
        join: g in Guild,
        on: g.id == r.guild_id,
        where: not is_nil(g.deleted_at) and not is_nil(r.icon_blake3),
        select: r.icon_blake3
    )
  end

  defp purge_messages(channel_id, removed \\ 0) do
    # Порция и снятие ссылок на её файлы — одним вызовом функции базы `purge_channel_messages` (Р205,
    # Р314): вложения ставит в очередь триггер их таблицы, картинки превью — функция.
    %{rows: [[count]]} =
      Repo.query!("SELECT purge_channel_messages($1, $2)", [channel_id, @purge_batch])

    if count == @purge_batch,
      do: purge_messages(channel_id, removed + count),
      else: removed + count
  end

  defp drop_stale do
    before = DateTime.add(DateTime.utc_now(), -@stale_days * 86_400, :second)

    {guild_invites, _} =
      Repo.delete_all(from i in Kitsulan.Guilds.Invite, where: i.expires_at < ^before)

    {instance_invites, _} =
      Repo.delete_all(from i in Kitsulan.Instance.Invite, where: i.expires_at < ^before)

    {devices, _} = Repo.delete_all(from d in Device, where: d.revoked_at < ^before)
    {codes, _} = Repo.delete_all(from c in RecoveryCode, where: c.used_at < ^before)

    %{
      guild_invites: guild_invites,
      instance_invites: instance_invites,
      revoked_devices: devices,
      used_recovery_codes: codes
    }
  end

  @impl true
  def init(opts) do
    interval = Keyword.get(opts, :interval_ms, @interval_ms)
    Process.send_after(self(), :sweep, interval)
    {:ok, interval}
  end

  @impl true
  def handle_info(:sweep, interval) do
    # В кластере ядра (Р342) — у лидера: уборка одна на кластер.
    try do
      removed = if Kitsulan.Cluster.leader?(), do: sweep(), else: []

      if Enum.any?(removed, fn {_what, count} -> count > 0 end),
        do: Logger.info("уборка: #{inspect(removed)}")
    rescue
      exception -> Logger.error("уборка упала: " <> Exception.message(exception))
    end

    Process.send_after(self(), :sweep, interval)
    {:noreply, interval}
  end
end
