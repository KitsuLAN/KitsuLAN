defmodule Kitsulan.Files.Swarm do
  @moduledoc "Поколение пропусков на пользователя и пространство. Неподтверждённый отзыв остаётся в очереди."
  alias Kitsulan.{Error, Files, Messages, Repo}
  alias Kitsulan.Guilds.{Commands, Server}

  # Удаление участия и первая выдача упорядочены блокировкой строки members.
  defp generation(0, ns, user), do: {:ok, ensure_epoch(ns, user)}

  defp generation(guild, ns, user) do
    Repo.transaction(fn ->
      case Repo.query!("SELECT 1 FROM members WHERE guild_id=$1 AND user_id=$2 FOR SHARE", [
             guild,
             user
           ]).rows do
        [] -> Repo.rollback(Error.new(:permission_denied, "нет участия в сообществе"))
        _ -> ensure_epoch(ns, user)
      end
    end)
  end

  defp ensure_epoch(ns, user) do
    Repo.query!(
      "INSERT INTO swarm_epochs(namespace,user_id,epoch,pending) VALUES ($1,$2,0,false) ON CONFLICT DO NOTHING",
      [ns, user]
    )

    [[epoch]] =
      Repo.query!("SELECT epoch FROM swarm_epochs WHERE namespace=$1 AND user_id=$2", [ns, user]).rows

    epoch
  end

  def issue(guild, user, r) do
    ns = Files.namespace(guild, r.channel_id)

    with {:ok, claims} <- resource(ns, r),
         {:ok, epoch} <- if(r.download_only, do: {:ok, 0}, else: generation(guild, ns, user)) do
      Files.swarm_pass(user, ns, claims, epoch)
    end
  end

  defp resource(ns, %{
         channel_id: id,
         blake3: <<_::256>> = hash,
         swarm: "",
         download_only: download
       }) do
    case Repo.query!(
           "SELECT 1 FROM message_attachments WHERE channel_id=$1 AND namespace=$2 AND blake3=$3 LIMIT 1",
           [id, ns, hash]
         ).rows do
      [] ->
        missing()

      _ ->
        {:ok,
         %{
           "action" => if(download, do: "cas:download", else: "cas:swarm2"),
           "resource" => "blake3:" <> hex(hash)
         }}
    end
  end

  defp resource(ns, %{
         channel_id: id,
         swarm: <<_::160>> = swarm,
         blake3: hash,
         download_only: false
       })
       when byte_size(hash) in [0, 32] do
    case Repo.query!(
           "SELECT 1 FROM message_torrents WHERE channel_id=$1 AND namespace=$2 AND swarm=$3 AND attachment_blake3 IS NOT DISTINCT FROM $4::bytea LIMIT 1",
           [id, ns, swarm, if(hash != "", do: hash)]
         ).rows do
      [] ->
        missing()

      _ ->
        {:ok,
         %{
           "action" => "cas:swarm2",
           "resource" => "btih:" <> hex(swarm),
           "attachment" => if(hash != "", do: hex(hash))
         }}
    end
  end

  defp resource(_, _), do: {:error, Error.invalid("blake3", "нужен файл или рой")}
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

    Enum.count(rows, fn [ns, user, epoch] -> deliver(ns, user, epoch) end)
  end

  defp deliver(ns, user, epoch) do
    now = System.system_time(:second)

    token =
      Files.sign(%{
        "action" => "cas:revoke_swarm",
        "namespace" => ns,
        "sub" => to_string(user),
        "epoch" => epoch,
        "iat" => now,
        "exp" => now + 60
      })

    sent =
      with {:ok, base} <- Files.internal_base(),
           {:ok, %{status: 200, body: %{"revoked" => true}}} <-
             Req.post("#{base}/v1/ns/#{ns}/swarm/revoke",
               headers: [{"kitsunebi-passport", token}],
               retry: false,
               redirect: false,
               receive_timeout: 3000
             ) do
        true
      else
        _ -> false
      end

    Repo.query!(
      "UPDATE swarm_epochs SET pending=pending AND NOT $4::boolean,attempted_at=now() WHERE namespace=$1 AND user_id=$2 AND epoch=$3",
      [ns, user, epoch, sent]
    )

    sent
  end
end
