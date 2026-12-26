defmodule Kitsulan.Files.Swarm do
  @moduledoc "Поколение пропусков на пользователя и пространство. Неподтверждённый отзыв остаётся в очереди."
  alias Kitsulan.{Error, Files, Messages, Repo}
  alias Kitsulan.Guilds.{Commands, Server}

  # Удаление участия и первая выдача упорядочены блокировкой строки members.
  defp generation(0, ns, user), do: ensure_epoch(ns, user)

  defp generation(guild, ns, user) do
    case Repo.query!("SELECT 1 FROM members WHERE guild_id=$1 AND user_id=$2 FOR SHARE", [
           guild,
           user
         ]).rows do
      [] -> Repo.rollback(Error.new(:permission_denied, "нет участия в сообществе"))
      _ -> ensure_epoch(ns, user)
    end
  end

  defp ensure_epoch(ns, user) do
    Repo.query!(
      "INSERT INTO swarm_epochs(namespace,user_id,epoch,pending) VALUES ($1,$2,0,false) ON CONFLICT DO NOTHING",
      [ns, user]
    )

    [[epoch]] =
      Repo.query!("SELECT epoch FROM swarm_epochs WHERE namespace=$1 AND user_id=$2 FOR UPDATE", [
        ns,
        user
      ]).rows

    epoch
  end

  def issue(guild, user, r) do
    ns = Files.namespace(guild, r.channel_id)

    with {:ok, first} <- Messages.History.floor(guild, user, r.channel_id),
         {:ok, claims} <- resource(ns, r, first) do
      if r.download_only do
        Files.swarm_pass(user, ns, claims, 0)
      else
        Repo.transaction(fn ->
          if guild == 0 do
            # Исключение и повторное добавление могут сменить окно между проверкой и выдачей.
            case Repo.query!(
                   "SELECT history_floor FROM direct_group_members WHERE channel_id=$1 AND user_id=$2 FOR SHARE",
                   [r.channel_id, user]
                 ).rows do
              [[^first]] ->
                :ok

              [] ->
                unless Repo.get_by(Kitsulan.Direct.Participant,
                         channel_id: r.channel_id,
                         user_id: user
                       ),
                       do: Repo.rollback(elem(missing(), 1))

              _ ->
                Repo.rollback(elem(missing(), 1))
            end
          end

          epoch = generation(guild, ns, user)
          days = Application.get_env(:kitsulan, :swarm_pass_days, 0)
          expires = if days == 0, do: 0, else: System.system_time(:second) + days * 86400

          [[serial]] =
            Repo.query!(
              """
                INSERT INTO swarm_grants(namespace,user_id,resource,epoch,expires) VALUES($1,$2,$3,$4,$5)
                ON CONFLICT(namespace,user_id,resource) DO UPDATE SET active=true,
                  expires=CASE WHEN NOT swarm_grants.active THEN excluded.expires
                    WHEN least(swarm_grants.expires,excluded.expires)=0 THEN 0
                    ELSE greatest(swarm_grants.expires,excluded.expires) END,
                  checked_at=now(),seq=swarm_grants.seq+1,
                  pending=swarm_grants.pending OR swarm_grants.blocked,blocked=false
                RETURNING serial
              """,
              [ns, user, claims["resource"], epoch, expires]
            ).rows

          case Files.swarm_pass(user, ns, Map.put(claims, "serial", serial), epoch) do
            {:ok, pass} -> pass
            {:error, error} -> Repo.rollback(error)
          end
        end)
      end
    end
  end

  defp resource(
         ns,
         %{
           channel_id: id,
           blake3: <<_::256>> = hash,
           swarm: "",
           download_only: download
         },
         first
       ) do
    case Repo.query!(
           "SELECT 1 FROM message_attachments WHERE channel_id=$1 AND namespace=$2 AND blake3=$3 AND message_id >= $4 LIMIT 1",
           [id, ns, hash, first]
         ).rows do
      [] ->
        missing()

      _ ->
        {:ok,
         %{
           "action" => if(download, do: "cas:download", else: "cas:swarm4"),
           "resource" => "blake3:" <> hex(hash)
         }}
    end
  end

  defp resource(
         ns,
         %{
           channel_id: id,
           swarm: <<_::160>> = swarm,
           blake3: hash,
           download_only: false
         },
         first
       )
       when byte_size(hash) in [0, 32] do
    case Repo.query!(
           "SELECT 1 FROM message_torrents WHERE channel_id=$1 AND namespace=$2 AND swarm=$3 AND attachment_blake3 IS NOT DISTINCT FROM $4::bytea AND message_id >= $5 LIMIT 1",
           [id, ns, swarm, if(hash != "", do: hash), first]
         ).rows do
      [] ->
        missing()

      _ ->
        {:ok,
         %{
           "action" => "cas:swarm4",
           "resource" => "btih:" <> hex(swarm),
           "attachment" => if(hash != "", do: hex(hash))
         }}
    end
  end

  defp resource(_, _, _), do: {:error, Error.invalid("blake3", "нужен файл или рой")}
  defp missing, do: {:error, Error.new(:not_found, "раздача не найдена в канале")}
  defp hex(b), do: Base.encode16(b, case: :lower)

  def revoke(actor, r) do
    user = if r.user_id == 0, do: actor, else: r.user_id

    with :ok <- authorize(actor, user, r) do
      ns = Files.namespace(r.guild_id, r.channel_id)

      [[epoch]] =
        Repo.query!(
          "INSERT INTO swarm_epochs(namespace,user_id,epoch) VALUES ($1,$2,1) ON CONFLICT(namespace,user_id) DO UPDATE SET epoch=swarm_epochs.epoch+1,pending=true,attempted_at=NULL RETURNING epoch",
          [ns, user]
        ).rows

      {:ok, not deliver(ns, user, epoch)}
    end
  end

  defp authorize(actor, user, %{guild_id: guild, channel_id: 0})
       when guild in 1..9_223_372_036_854_775_807 and user in 1..9_223_372_036_854_775_807 do
    with {:ok, :allowed} <- Server.run(guild, {Commands, :authorize_swarm_revoke, [actor, user]}),
         do: :ok
  end

  defp authorize(actor, actor, %{guild_id: 0, channel_id: id})
       when id in 1..9_223_372_036_854_775_807 do
    case Messages.route(id) do
      {:ok, 0} -> Messages.authorize(0, actor, id, [:view_channel])
      _ -> {:error, Error.new(:permission_denied, "нет доступа к диалогу")}
    end
  end

  defp authorize(_, _, _), do: {:error, Error.new(:permission_denied, "нельзя отозвать пропуска")}

  def drain do
    rows =
      Repo.query!(
        "SELECT namespace,user_id,epoch FROM swarm_epochs WHERE pending ORDER BY attempted_at NULLS FIRST LIMIT 10"
      ).rows

    bulk = Enum.count(rows, fn [ns, user, epoch] -> deliver(ns, user, epoch) end)
    reconcile()

    pending =
      Repo.query!(
        "SELECT namespace,user_id,resource,epoch,serial,seq,blocked FROM swarm_grants WHERE pending ORDER BY attempted_at NULLS FIRST LIMIT 20"
      ).rows

    bulk + Enum.count(pending, &sync/1)
  end

  @doc "При закрытом входе после восстановления повторяет даже уже подтверждённые отзывы и сверяет SQLite."
  def restore! do
    count = replay(["", 0, ""], 0)

    [[false]] =
      Repo.query!(
        "SELECT EXISTS(SELECT FROM swarm_epochs WHERE pending) OR EXISTS(SELECT FROM swarm_grants WHERE pending)"
      ).rows

    count
  end

  # Сначала поколение участника, затем его раздачи. При недоступности или
  # несовпадении состояния прерываем восстановление до открытия внешнего входа.
  defp replay(cursor, count) do
    page =
      Repo.query!(
        """
          SELECT * FROM (
            SELECT namespace,user_id,'' COLLATE "C" AS resource,epoch,NULL::bigint,NULL::bigint,false
            FROM swarm_epochs
            UNION ALL
            SELECT namespace,user_id,resource,epoch,serial,seq,blocked FROM swarm_grants
          ) AS states
          WHERE (namespace,user_id,resource)>($1,$2,$3)
          ORDER BY namespace,user_id,resource LIMIT 100
        """,
        cursor
      ).rows

    for [ns, user, resource, epoch, _, _, _] = row <- page do
      ok = if resource == "", do: deliver(ns, user, epoch, true), else: sync(row, true)

      unless ok,
        do:
          raise("Kitsunebi не подтвердил состояние пропусков. Оставьте внешний доступ закрытым.")
    end

    total = count + length(page)
    if length(page) == 100, do: replay(Enum.take(List.last(page), 3), total), else: total
  end

  defp deliver(ns, user, epoch, verify \\ false) do
    now = System.system_time(:second)

    token =
      Files.sign(%{
        "action" => "cas:revoke_swarm",
        "verify" => verify,
        "namespace" => ns,
        "sub" => Files.swarm_subject(ns, user),
        "epoch" => epoch,
        "iat" => now,
        "exp" => now + 60
      })

    sent = send_control(ns, token, verify)

    Repo.query!(
      "UPDATE swarm_epochs SET pending=pending AND NOT $4::boolean,attempted_at=now() WHERE namespace=$1 AND user_id=$2 AND epoch=$3",
      [ns, user, epoch, sent]
    )

    sent
  end

  defp send_control(ns, token, verify) do
    with {:ok, base} <- Files.internal_base(),
         {:ok, %{status: 200, body: %{"revoked" => true} = body}} <-
           Req.post("#{base}/v1/ns/#{ns}/swarm/revoke",
             headers: [{"kitsunebi-passport", token}],
             retry: false,
             redirect: false,
             receive_timeout: 3000
           ) do
      not verify or body["verified"] == true
    else
      _ -> false
    end
  end

  def list(user, r) do
    with :ok <- authorize(user, user, r) do
      ns = Files.namespace(r.guild_id, r.channel_id)

      rows =
        Repo.query!(
          """
            SELECT resource,blocked,pending,expires FROM swarm_grants
            WHERE namespace=$1 AND user_id=$2 AND active AND resource>$3 AND (expires=0 OR expires>$4)
            ORDER BY resource LIMIT 51
          """,
          [ns, user, r.after_resource, System.system_time(:second)]
        ).rows

      {page, rest} = Enum.split(rows, 50)

      passes =
        for [resource, blocked, pending, expires] <- page do
          %Kitsulan.Message.V1.SwarmPass{
            resource: resource,
            web_blocked: blocked,
            pending: pending,
            expires_at_ms: expires * 1000
          }
        end

      {:ok, passes, if(rest == [], do: "", else: List.last(passes).resource)}
    end
  end

  def revoke_one(user, r) do
    with :ok <- authorize(user, user, r) do
      ns = Files.namespace(r.guild_id, r.channel_id)

      case Repo.query!(
             """
               UPDATE swarm_grants SET active=false,serial=serial+1,seq=seq+1,
                 blocked=false,pending=true,attempted_at=NULL
               WHERE namespace=$1 AND user_id=$2 AND resource=$3 AND active
               RETURNING namespace,user_id,resource,epoch,serial,seq,blocked
             """,
             [ns, user, r.resource]
           ).rows do
        [] -> missing()
        [row] -> {:ok, not sync(row)}
      end
    end
  end

  defp sync([ns, user, resource, epoch, serial, seq, blocked], verify \\ false) do
    now = System.system_time(:second)

    token =
      Files.sign(%{
        "action" => "cas:swarm_state",
        "verify" => verify,
        "namespace" => ns,
        "sub" => Files.swarm_subject(ns, user),
        "resource" => resource,
        "epoch" => epoch,
        "serial" => serial,
        "seq" => seq,
        "blocked" => blocked,
        "iat" => now,
        "exp" => now + 60
      })

    sent = send_control(ns, token, verify)

    Repo.query!(
      """
        UPDATE swarm_grants SET pending=pending AND NOT $6::boolean,attempted_at=now()
        WHERE namespace=$1 AND user_id=$2 AND resource=$3 AND epoch=$4 AND seq=$5
      """,
      [ns, user, resource, epoch, seq, sent]
    )

    sent
  end

  # Не держим транзакцию во время обращения к процессу сообщества.
  # Одновременный экспорт или отзыв меняет seq и отменяет устаревшую проверку.
  defp reconcile do
    rows =
      Repo.query!(
        """
          SELECT namespace,user_id,resource,epoch,seq FROM swarm_grants
          WHERE active AND (expires=0 OR expires>$1) ORDER BY checked_at LIMIT 100
        """,
        [System.system_time(:second)]
      ).rows

    for [ns, user, resource, epoch, seq] <- rows do
      blocked = not readable?(ns, user, resource)

      Repo.query!(
        """
          UPDATE swarm_grants SET checked_at=clock_timestamp(),blocked=$6,
            seq=seq+CASE WHEN blocked<>$6 THEN 1 ELSE 0 END,
            pending=pending OR blocked<>$6
          WHERE namespace=$1 AND user_id=$2 AND resource=$3 AND epoch=$4 AND seq=$5 AND active
        """,
        [ns, user, resource, epoch, seq, blocked]
      )
    end
  end

  defp readable?(ns, user, resource) do
    {query, hex} =
      case resource do
        "blake3:" <> hex ->
          {"SELECT channel_id,max(message_id) FROM message_attachments WHERE namespace=$1 AND blake3=$2 GROUP BY channel_id",
           hex}

        "btih:" <> hex ->
          {"SELECT channel_id,max(message_id) FROM message_torrents WHERE namespace=$1 AND swarm=$2 GROUP BY channel_id",
           hex}
      end

    Repo.query!(query, [ns, Base.decode16!(hex, case: :lower)]).rows
    |> Enum.any?(fn [id, last] ->
      with {:ok, guild} <- Messages.route(id) do
        Files.namespace(guild, id) == ns and
          Messages.History.authorize(guild, user, id, last) == :ok
      else
        _ -> false
      end
    end)
  end
end
