defmodule Kitsulan.Reports.Review do
  @moduledoc """
  Разбор жалоб администратором инстанса (Р365) — для панели: очередь с отбором, карточка жалобы,
  решение (меры приняты, нарушения нет, дубликат), заметки, удаление жалобы и сообщения, на которое
  жалуются. Каждое действие — в журнал инстанса (`report.*`, цель — жалоба).

  Удалённое сообщение остаётся в снимке жалобы: по нему решают. Удалённая жалоба отпускает файлы снимка
  через очередь (`Kitsulan.Files.release!/1`) — и удалённая администратором, и решённая после срока
  хранения (`sweep/0`).

  Подача и разбор шлют `:reports_changed` в `topic/0`: панель держит по нему счётчик нерешённых в меню.
  """

  import Ecto.Query

  alias Kitsulan.{Audit, Error, Files, Instance, Messages, Repo, Snowflake}
  alias Kitsulan.Guilds.Guild
  alias Kitsulan.Identity.User
  alias Kitsulan.Reports.{Flows, Note, Report}

  @topic "admin:reports"
  @max_note 2000
  @resolutions [:actioned, :no_violation, :duplicate]
  @sweep_batch 500

  @typedoc """
  Отбор очереди: `status` — нерешённые, решённые или все; `target` — вид цели; `urgent` — только
  срочные; `reason` — ключ причины; `user_id` — на этого человека; `guild_id` — в этом сообществе.
  """
  @type filter :: %{
          optional(:status) => :pending | :resolved | :all,
          optional(:target) => :message | :user | :guild | nil,
          optional(:urgent) => boolean(),
          optional(:reason) => String.t() | nil,
          optional(:user_id) => non_neg_integer() | nil,
          optional(:guild_id) => non_neg_integer() | nil
        }

  @doc "Тема PubSub панели: `:reports_changed` — очередь изменилась."
  @spec topic() :: String.t()
  def topic, do: @topic

  @doc "Сообщить панели, что очередь изменилась."
  @spec changed() :: :ok
  def changed, do: Phoenix.PubSub.broadcast(Kitsulan.PubSub, @topic, :reports_changed)

  @doc "Итоги решения."
  @spec resolutions() :: [atom()]
  def resolutions, do: @resolutions

  @doc "Предел заметки, символов."
  @spec max_note() :: pos_integer()
  def max_note, do: @max_note

  @doc "Сколько жалоб ждут решения."
  @spec pending_count() :: non_neg_integer()
  def pending_count,
    do: Repo.aggregate(from(r in Report, where: is_nil(r.resolved_at)), :count)

  @doc """
  Очередь: срочные нерешённые, потом нерешённые, потом решённые — в каждой части новые первыми.
  Строка — жалоба без снимка и пути, пожаловавшийся и тот, на кого жалуются (`nil` — учётной записи
  нет), имя сообщества и начало сообщения из снимка.
  """
  @spec list(filter(), non_neg_integer(), pos_integer()) :: [map()]
  def list(filter, offset, limit) do
    fields = Report.__schema__(:fields) -- [:evidence, :steps]

    rows =
      from(r in Report,
        order_by: [
          desc: fragment("? IS NULL AND ?", r.resolved_at, r.urgent),
          desc: fragment("? IS NULL", r.resolved_at),
          desc: r.id
        ],
        offset: ^offset,
        limit: ^limit,
        select: %{
          report: struct(r, ^fields),
          snippet:
            fragment(
              "(SELECT m->>'content' FROM jsonb_array_elements(?->'messages') m WHERE (m->>'reported')::boolean LIMIT 1)",
              r.evidence
            ),
          guild_name: fragment("?->'guild'->>'name'", r.evidence),
          profile_name: fragment("?->'profile'->>'username'", r.evidence)
        }
      )
      |> filtered(filter)
      |> Repo.all()

    users = users_by_id(Enum.flat_map(rows, &[&1.report.reporter_id, &1.report.reported_user_id]))
    guilds = guild_names(Enum.map(rows, & &1.report.guild_id))

    for row <- rows do
      report = row.report

      Map.merge(row, %{
        reporter: users[report.reporter_id],
        reported: users[report.reported_user_id],
        guild_name: guilds[report.guild_id] || row.guild_name,
        snippet: row.snippet && String.slice(row.snippet, 0, 200)
      })
    end
  end

  defp filtered(query, filter) do
    query =
      case Map.get(filter, :status, :pending) do
        :pending -> where(query, [r], is_nil(r.resolved_at))
        :resolved -> where(query, [r], not is_nil(r.resolved_at))
        :all -> query
      end

    Enum.reduce(filter, query, fn
      {:target, target}, q when target in [:message, :user, :guild] ->
        where(q, [r], r.target == ^target)

      {:urgent, true}, q ->
        where(q, [r], r.urgent)

      {:reason, reason}, q when is_binary(reason) and reason != "" ->
        where(q, [r], r.reason == ^reason)

      {:user_id, id}, q when is_integer(id) ->
        where(q, [r], r.reported_user_id == ^id)

      {:guild_id, id}, q when is_integer(id) ->
        where(q, [r], r.guild_id == ^id)

      _, q ->
        q
    end)
  end

  @doc """
  Карточка жалобы: сама жалоба, путь по форме словами панели (`Kitsulan.Reports.Flows.describe/3`, по-русски),
  заметки, люди по id (пожаловавшийся, на кого жалуются, кто решил, авторы заметок), сообщество и есть
  ли ещё сообщение, на которое жалуются.
  """
  @spec card(non_neg_integer()) :: {:ok, map()} | {:error, Error.t()}
  def card(id) do
    case Repo.get(Report, id) do
      nil ->
        not_found()

      report ->
        notes = Repo.all(from n in Note, where: n.report_id == ^id, order_by: n.id)

        users =
          users_by_id(
            [report.reporter_id, report.reported_user_id, report.resolved_by_id] ++
              Enum.map(notes, & &1.author_id)
          )

        {:ok,
         %{
           report: report,
           answers: Flows.describe(report.steps, "ru", Instance.settings().name),
           notes: notes,
           users: users,
           guild: report.guild_id && Repo.get(Guild, report.guild_id),
           message_present: message_present?(report)
         }}
    end
  end

  defp message_present?(%Report{target: :message, channel_id: channel, message_id: message}),
    do: Messages.Store.found(channel, [message]) != []

  defp message_present?(_report), do: false

  @doc "Человек для подписи отбора «на кого»; нет — nil."
  @spec user(non_neg_integer()) :: User.t() | nil
  def user(id), do: Repo.get(User, id)

  @doc "Название сообщества для подписи отбора «где»; нет — nil."
  @spec guild_name(non_neg_integer()) :: String.t() | nil
  def guild_name(id), do: guild_names([id])[id]

  @doc "Решить жалобу. Решённую второй раз — нельзя: CONFLICT (`version_changed`), её решил кто-то раньше."
  @spec resolve(Audit.actor(), non_neg_integer(), atom()) :: :ok | {:error, Error.t()}
  def resolve({:panel, admin_id} = actor, id, resolution) when resolution in @resolutions do
    Repo.transaction(fn ->
      query = from(r in Report, where: r.id == ^id and is_nil(r.resolved_at))

      case Repo.update_all(query,
             set: [
               resolution: resolution,
               resolved_by_id: admin_id,
               resolved_at: DateTime.utc_now()
             ]
           ) do
        {1, _} ->
          Audit.instance!(actor, %{
            kind: "report.resolve",
            target_kind: "report",
            target_id: id,
            changes: %{"resolution" => [nil, Atom.to_string(resolution)]}
          })

        {0, _} ->
          Repo.rollback(
            if Repo.exists?(from r in Report, where: r.id == ^id),
              do: Error.new(:conflict, "жалобу уже решили", reason: :version_changed),
              else: not_found_error()
          )
      end
    end)
    |> done()
  end

  @doc "Заметка администратора к жалобе: только добавляется."
  @spec add_note(Audit.actor(), non_neg_integer(), String.t()) ::
          {:ok, Note.t()} | {:error, Error.t()}
  def add_note({:panel, admin_id} = actor, id, body) do
    body = String.trim(body)

    cond do
      body == "" ->
        {:error, Error.invalid("body", "пустая заметка", reason: :required)}

      String.length(body) > @max_note ->
        {:error, Error.invalid("body", "не длиннее #{@max_note} символов", reason: :too_long)}

      true ->
        Repo.transaction(fn ->
          unless Repo.exists?(from r in Report, where: r.id == ^id),
            do: Repo.rollback(not_found_error())

          note =
            Repo.insert!(%Note{
              id: Snowflake.next_id(),
              report_id: id,
              author_id: admin_id,
              body: body
            })

          Audit.instance!(actor, %{kind: "report.note", target_kind: "report", target_id: id})
          note
        end)
    end
  end

  @doc "Удалить жалобу вместе с заметками; файлы снимка — через очередь."
  @spec delete(Audit.actor(), non_neg_integer()) :: :ok | {:error, Error.t()}
  def delete(actor, id) do
    Repo.transaction(fn ->
      case Repo.one(from r in Report, where: r.id == ^id, lock: "FOR UPDATE") do
        nil ->
          Repo.rollback(not_found_error())

        report ->
          Repo.delete!(report)
          Files.release!(report.files)

          Audit.instance!(actor, %{
            kind: "report.delete",
            target_kind: "report",
            target_id: id,
            changes: %{
              "target" => [Atom.to_string(report.target), nil],
              "reason" => [report.reason, nil]
            }
          })
      end
    end)
    |> done()
  end

  @doc """
  Удалить сообщение, на которое жалуются (`Kitsulan.Messages.admin_delete/3`): в снимке жалобы оно
  остаётся. Ответ — сколько удалено: 0 — его уже нет.
  """
  @spec delete_message(Audit.actor(), non_neg_integer()) :: {:ok, 0 | 1} | {:error, Error.t()}
  def delete_message(actor, id) do
    with {:ok, report} <- fetch(id),
         :ok <- message_report(report),
         {:ok, deleted} <- delete_reported(report) do
      if deleted == 1 do
        Audit.instance!(actor, %{
          kind: "report.message_delete",
          target_kind: "report",
          target_id: id,
          changes: %{
            "message" => [Integer.to_string(report.message_id), nil],
            "channel" => Integer.to_string(report.channel_id)
          }
        })
      end

      {:ok, deleted}
    end
  end

  defp message_report(%Report{target: :message}), do: :ok

  defp message_report(_report),
    do: {:error, Error.new(:failed_precondition, "жалоба не на сообщение")}

  # Канала уже нет — нет и сообщения.
  defp delete_reported(%Report{channel_id: channel_id, message_id: message_id}) do
    case Messages.route(channel_id) do
      {:ok, guild_id} -> Messages.admin_delete(guild_id, channel_id, message_id)
      {:error, %Error{code: :not_found}} -> {:ok, 0}
      {:error, error} -> {:error, error}
    end
  end

  @doc """
  Уборка (`Kitsulan.Janitor`): решённые жалобы старше `report_retention_days` настроек инстанса — с
  заметками, а файлы снимка — в очередь снятия ссылок. Порциями по #{@sweep_batch}, каждая своей
  транзакцией. Нерешённые хранятся до решения. Сколько удалено.
  """
  @spec sweep() :: non_neg_integer()
  def sweep do
    days = Instance.settings().report_retention_days
    sweep_before(DateTime.add(DateTime.utc_now(), -days * 86_400, :second), 0)
  end

  defp sweep_before(before, removed) do
    {:ok, count} =
      Repo.transaction(fn ->
        ids =
          Repo.all(
            from r in Report,
              where: r.resolved_at < ^before,
              order_by: r.resolved_at,
              limit: @sweep_batch,
              lock: "FOR UPDATE SKIP LOCKED",
              select: r.id
          )

        {count, files} = Repo.delete_all(from r in Report, where: r.id in ^ids, select: r.files)
        Files.release!(List.flatten(files))
        count
      end)

    if count > 0, do: changed()

    if count == @sweep_batch,
      do: sweep_before(before, removed + count),
      else: removed + count
  end

  defp fetch(id) do
    case Repo.get(Report, id) do
      nil -> not_found()
      report -> {:ok, report}
    end
  end

  defp done({:ok, _}) do
    changed()
    :ok
  end

  defp done({:error, error}), do: {:error, error}

  defp not_found, do: {:error, not_found_error()}
  defp not_found_error, do: Error.new(:not_found, "жалобы нет")

  defp users_by_id(ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()
    Repo.all(from u in User, where: u.id in ^ids) |> Map.new(&{&1.id, &1})
  end

  defp guild_names(ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()
    Repo.all(from g in Guild, where: g.id in ^ids, select: {g.id, g.name}) |> Map.new()
  end
end
