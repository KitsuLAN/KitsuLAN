defmodule Kitsulan.Guilds.AuditLog do
  @moduledoc """
  Журнал действий сообщества (паритет 2.1, Р149, Р363) — область `guild` таблицы `Kitsulan.Audit`.

  Вид записи в базе — строка (`member.kick`), как в журнале инстанса; наружу — `guild.v1.AuditAction`, номера
  как у Fluxer. У записи — имя цели на момент действия (представление данных: запись читается и после
  удаления цели), «было → стало» по полям контракта и подробности. Имён людей журнал не хранит — их берут при
  чтении (Р149: без личных данных).

  Читает участник с `view_audit_log`; записи о приватной ветке — её участники и модераторы веток канала.
  """

  import Ecto.Query

  alias Kitsulan.{Audit, Error, Repo}
  alias Kitsulan.Guilds.{Permissions, State}
  alias Kitsulan.Identity.User

  # Вид записи → вид Fluxer.
  @actions %{
    "guild.update" => :AUDIT_ACTION_GUILD_UPDATE,
    "guild.ownership_inherited" => :AUDIT_ACTION_GUILD_UPDATE,
    "channel.create" => :AUDIT_ACTION_CHANNEL_CREATE,
    "channel.update" => :AUDIT_ACTION_CHANNEL_UPDATE,
    "channel.delete" => :AUDIT_ACTION_CHANNEL_DELETE,
    "overwrite.create" => :AUDIT_ACTION_CHANNEL_OVERWRITE_CREATE,
    "overwrite.update" => :AUDIT_ACTION_CHANNEL_OVERWRITE_UPDATE,
    "overwrite.delete" => :AUDIT_ACTION_CHANNEL_OVERWRITE_DELETE,
    "member.kick" => :AUDIT_ACTION_MEMBER_KICK,
    "member.ban" => :AUDIT_ACTION_MEMBER_BAN_ADD,
    "member.unban" => :AUDIT_ACTION_MEMBER_BAN_REMOVE,
    "member.update" => :AUDIT_ACTION_MEMBER_UPDATE,
    "member.roles" => :AUDIT_ACTION_MEMBER_ROLE_UPDATE,
    "member.move" => :AUDIT_ACTION_MEMBER_MOVE,
    "member.disconnect" => :AUDIT_ACTION_MEMBER_DISCONNECT,
    "role.create" => :AUDIT_ACTION_ROLE_CREATE,
    "role.update" => :AUDIT_ACTION_ROLE_UPDATE,
    "role.delete" => :AUDIT_ACTION_ROLE_DELETE,
    "invite.create" => :AUDIT_ACTION_INVITE_CREATE,
    "invite.delete" => :AUDIT_ACTION_INVITE_DELETE,
    "webhook.create" => :AUDIT_ACTION_WEBHOOK_CREATE,
    "webhook.rename" => :AUDIT_ACTION_WEBHOOK_UPDATE,
    "webhook.rotate" => :AUDIT_ACTION_WEBHOOK_UPDATE,
    "webhook.delete" => :AUDIT_ACTION_WEBHOOK_DELETE,
    "follow.create" => :AUDIT_ACTION_WEBHOOK_CREATE,
    "follow.delete" => :AUDIT_ACTION_WEBHOOK_DELETE,
    "emoji.create" => :AUDIT_ACTION_EMOJI_CREATE,
    "emoji.update" => :AUDIT_ACTION_EMOJI_UPDATE,
    "emoji.delete" => :AUDIT_ACTION_EMOJI_DELETE,
    "message.delete" => :AUDIT_ACTION_MESSAGE_DELETE,
    "message.bulk_delete" => :AUDIT_ACTION_MESSAGE_BULK_DELETE,
    "message.pin" => :AUDIT_ACTION_MESSAGE_PIN,
    "message.unpin" => :AUDIT_ACTION_MESSAGE_UNPIN,
    "sticker.create" => :AUDIT_ACTION_STICKER_CREATE,
    "sticker.update" => :AUDIT_ACTION_STICKER_UPDATE,
    "sticker.delete" => :AUDIT_ACTION_STICKER_DELETE,
    "thread.create" => :AUDIT_ACTION_THREAD_CREATE,
    "thread.update" => :AUDIT_ACTION_THREAD_UPDATE,
    "thread.delete" => :AUDIT_ACTION_THREAD_DELETE
  }

  @default_limit 50
  @max_limit 100

  @doc "Вид Fluxer для вида записи; неизвестный — UNSPECIFIED."
  @spec action(String.t()) :: atom()
  def action(kind), do: Map.get(@actions, kind, :AUDIT_ACTION_UNSPECIFIED)

  @doc "Все виды записей сообщества."
  @spec kinds() :: [String.t()]
  def kinds, do: Map.keys(@actions)

  @doc "Виды записей одного вида Fluxer."
  @spec kinds_for(atom()) :: [String.t()]
  def kinds_for(action), do: for({kind, ^action} <- @actions, do: kind)

  @doc "Записать действие в журнал сообщества (в транзакции действия)."
  @spec record!(non_neg_integer(), Audit.actor(), Audit.entry()) :: :ok
  def record!(guild_id, actor, %{kind: kind} = entry) do
    unless Map.has_key?(@actions, kind),
      do: raise(ArgumentError, "неизвестный вид журнала: #{kind}")

    Audit.guild!(guild_id, actor, entry)
  end

  @doc """
  Записи журнала для `actor` (команда процесса сообщества): `params` — `before_id`, `actor_id` (0 — все),
  `action` (UNSPECIFIED — все), `limit` (1–100, 0 — 50). Ответ — записи и люди из них.
  """
  def list(%State{} = state, actor, params) do
    with :ok <- may_read(state, actor) do
      limit = if params.limit in 1..@max_limit, do: params.limit, else: @default_limit

      filters =
        [
          kinds:
            if(params.action in [nil, :AUDIT_ACTION_UNSPECIFIED],
              do: kinds(),
              else: kinds_for(params.action)
            ),
          actor_id: if(params.actor_id in [nil, 0], do: nil, else: params.actor_id)
        ]
        |> Enum.reject(fn {_key, value} -> value == nil end)

      entries = page(state, actor, filters, params.before_id, limit, [])
      {:ok, %{entries: entries, users: users(entries)}, state, []}
    end
  end

  defp may_read(state, actor) do
    cond do
      not Map.has_key?(state.members, actor) ->
        {:error, Error.new(:not_found, "гильдия не найдена")}

      Permissions.has?(Permissions.in_guild(state, actor), :view_audit_log) ->
        :ok

      true ->
        {:error, Error.new(:permission_denied, "нет права view_audit_log")}
    end
  end

  # Страница видимых записей: скрытые (приватные ветки) не уменьшают её — читаем дальше, пока не наберётся.
  defp page(state, actor, filters, before_id, limit, acc) do
    opts =
      filters ++ [limit: limit] ++ if(before_id in [nil, 0], do: [], else: [before_id: before_id])

    batch = Audit.entries({:guild, state.guild.id}, opts)
    acc = acc ++ visible(state, actor, batch)

    cond do
      length(acc) >= limit -> Enum.take(acc, limit)
      length(batch) < limit -> acc
      true -> page(state, actor, filters, List.last(batch).id, limit, acc)
    end
  end

  # Запись о приватной ветке — её участникам и модераторам веток канала.
  defp visible(state, actor, entries) do
    private =
      for e <- entries, e.options["private_thread"] == true, into: MapSet.new(), do: e.target_id

    joined =
      if MapSet.size(private) == 0 do
        MapSet.new()
      else
        ids = MapSet.to_list(private)

        Repo.all(
          from m in Kitsulan.Threads.Member,
            where: m.thread_id in ^ids and m.user_id == ^actor,
            select: m.thread_id
        )
        |> MapSet.new()
      end

    Enum.filter(entries, fn e ->
      e.options["private_thread"] != true or MapSet.member?(joined, e.target_id) or
        Permissions.has?(
          Permissions.in_channel(state, actor, e.options["channel_id"] || 0),
          :manage_threads
        )
    end)
  end

  # Кто действовал и люди — цели.
  defp users(entries) do
    ids =
      entries
      |> Enum.flat_map(fn e ->
        [e.actor_id] ++ if(e.target_kind == "user", do: [e.target_id], else: [])
      end)
      |> Enum.reject(&(&1 in [nil, 0]))
      |> Enum.uniq()

    if ids == [], do: [], else: Repo.all(from u in User, where: u.id in ^ids)
  end
end
