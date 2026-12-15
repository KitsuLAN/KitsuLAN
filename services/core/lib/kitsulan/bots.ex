defmodule Kitsulan.Bots do
  @moduledoc """
  Р413. У бота нет пользовательской сессии, учётных данных для входа или
  членства человека. Разрешения каждой установки принадлежат сообществу.
  """
  import Ecto.Query
  alias Kitsulan.{Error, Repo, Secret, Snowflake}
  alias Kitsulan.Identity.User
  alias Kitsulan.Guilds.{Commands, Server, State}

  @bot_flag Bitwise.bsl(1, 1)
  @deleted_flag Bitwise.bsl(1, 3)
  @max_id 9_223_372_036_854_775_807
  defp missing, do: Error.new(:not_found, "Бот или приложение не найдены")

  defp bots do
    from b in "application_bots",
      join: u in User,
      on: u.id == b.bot_id,
      select: %{
        application_id: b.application_id,
        bot_id: b.bot_id,
        name: u.display_name,
        requests_send: b.requests_send,
        requests_history: b.requests_history,
        requests_live: b.requests_live
      }
  end

  def owned(uid) do
    Repo.all(
      from b in subquery(bots()),
        join: a in "developer_applications",
        on: a.id == b.application_id,
        join: t in "application_bots",
        on: t.application_id == a.id,
        where: a.user_id == ^uid,
        select: {a.id, {b, not is_nil(t.token_hash)}}
    )
    |> Map.new()
  end

  def manage(uid, %{application_id: id} = request) when id in 1..@max_id do
    Repo.transaction(fn ->
      name =
        Repo.one(
          from a in "developer_applications",
            where: a.id == ^id and a.user_id == ^uid,
            select: a.name,
            lock: "FOR UPDATE"
        ) || Repo.rollback(missing())

      q = from b in "application_bots", where: b.application_id == ^id

      case {request.action, Repo.exists?(q)} do
        {:BOT_ACTION_CREATE, false} ->
          token = issue()

          bot =
            Repo.insert!(%User{
              id: Snowflake.next_id(),
              username: "bot." <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower),
              display_name: String.slice(name, 0, 32),
              flags: @bot_flag
            })

          Repo.insert_all("application_bots", [
            %{
              application_id: id,
              bot_id: bot.id,
              requests_send: request.request_send,
              requests_history: request.request_history,
              requests_live: request.request_live,
              token_hash: Secret.hash(token)
            }
          ])

          token

        {:BOT_ACTION_REQUEST_LIVE, true} ->
          Repo.update_all(q, set: [requests_live: true])
          ""

        {:BOT_ACTION_ROTATE, true} ->
          token = issue()
          Repo.update_all(q, set: [token_hash: Secret.hash(token)])
          token

        {:BOT_ACTION_REVOKE, true} ->
          Repo.update_all(q, set: [token_hash: nil])
          ""

        _ ->
          Repo.rollback(Error.invalid("action", "Действие недоступно"))
      end
    end)
  end

  def manage(_, _), do: {:error, missing()}

  defp issue, do: "klb_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  def authenticate("klb_" <> raw = token) when byte_size(raw) == 43 do
    case active(Secret.hash(token)) do
      nil -> :error
      info -> {:ok, info.bot_id}
    end
  end

  def authenticate(_), do: :error

  def active(hash), do: Repo.one(active_query(hash))

  def active_query(hash) do
    from b in "application_bots",
      join: u in User,
      on: u.id == b.bot_id,
      join: a in "developer_applications",
      on: a.id == b.application_id,
      join: owner in User,
      on: owner.id == a.user_id,
      where:
        b.token_hash == ^hash and is_nil(u.deactivated_at) and is_nil(u.deleted_at) and
          is_nil(owner.deactivated_at) and is_nil(owner.deleted_at) and is_nil(owner.deletion_at) and
          is_nil(owner.self_disabled_at),
      select: %{application_id: a.id, bot_id: u.id, name: a.name, requests_live: b.requests_live}
  end

  # Вызывается в транзакции под блокировкой приложений до каскадного удаления.
  def retire!(ids) do
    for id <-
          Repo.all(
            from b in "application_bots", where: b.application_id in ^ids, select: b.bot_id
          ) do
      Repo.update_all(from(u in User, where: u.id == ^id),
        set: [
          username: "deleted-#{id}",
          display_name: "",
          flags: Bitwise.bor(@bot_flag, @deleted_flag),
          deleted_at: DateTime.utc_now()
        ]
      )
    end
  end

  def guild(actor, action, %{guild_id: gid} = request) when gid in 1..@max_id do
    Server.run(gid, {__MODULE__, :command, [actor, action, request]})
  end

  def guild(_, _, _), do: {:error, missing()}

  def command(state, actor, action, request) do
    with {:ok, :ok, _, _} <- Commands.may_manage(state, actor),
         {:ok, result} <- Repo.transaction(fn -> perform(state, action, request) end) do
      if action in [:install, :remove], do: Kitsulan.BotEvents.refresh(request.application_id)
      {:ok, result, state, []}
    end
  end

  defp perform(state, :list, _) do
    Repo.all(
      from i in "guild_bots",
        join: b in subquery(bots()),
        on: b.application_id == i.application_id,
        where: i.guild_id == ^state.guild.id,
        order_by: i.application_id,
        select: %{bot: b, send: i.send, history: i.history, live: i.live}
    )
  end

  defp perform(state, action, %{application_id: id} = r) when id in 1..@max_id do
    gid = state.guild.id
    row = from i in "guild_bots", where: i.guild_id == ^gid and i.application_id == ^id

    case action do
      :remove ->
        if Repo.delete_all(row) == {0, nil}, do: Repo.rollback(missing())
        :ok

      _ ->
        bot =
          Repo.one(from b in bots(), where: b.application_id == ^id, lock: "FOR SHARE") ||
            Repo.rollback(missing())

        if State.banned?(state, bot.bot_id),
          do: Repo.rollback(Error.new(:permission_denied, "Бот заблокирован"))

        if action == :preview do
          bot
        else
          unless r.bot_id == bot.bot_id and (not r.send or bot.requests_send) and
                   (not r.history or bot.requests_history) and (not r.live or bot.requests_live),
                 do: Repo.rollback(Error.invalid("permissions", "Бот не запрашивал эти права"))

          Repo.insert_all(
            "guild_bots",
            [
              %{guild_id: gid, application_id: id, send: r.send, history: r.history, live: r.live}
            ],
            on_conflict: {:replace, [:send, :history, :live]},
            conflict_target: [:guild_id, :application_id]
          )

          :ok
        end
    end
  end

  defp perform(_, _, _), do: Repo.rollback(missing())
end
