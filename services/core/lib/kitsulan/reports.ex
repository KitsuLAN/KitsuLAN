defmodule Kitsulan.Reports do
  @moduledoc """
  Жалобы администраторам инстанса (паритет 2.4, Р365) — по образцу Fluxer: только администраторам
  инстанса (Р62), модераторам сообществ — позже.

  **Подача** (`submit/5`): путь по форме проверяется повтором (`Kitsulan.Reports.Flows`), цель — правилами
  доступа, снимок доказательств снимается вместе со ссылками на его файлы (`Kitsulan.Reports.Evidence`).

  **Повтор** — та же цель от того же человека: сообщение — за 365 дней, человек и сообщество — за сутки
  (ALREADY_EXISTS, `report_exists`); повтор срочной жалобы — прежняя жалоба, без ошибки.

  **Пределы** — числа Fluxer, за час: жалоб человека — 100; на сообщения — в одном канале 30, в одном
  сообществе 50, на одно сообщение от всех — 20 (RATE_LIMITED). Срочная жалоба их не проверяет и не
  тратит. Считаются по самой таблице жалоб: одинаково на всех узлах кластера и после перезапуска.

  Проверки повтора и пределов — до снимка (не тратить ссылки на файлы зря) и ещё раз в транзакции записи
  под замком строки пожаловавшегося: две одновременные подачи не разойдутся. Запись не удалась —
  ссылки на файлы снимка снимаются через очередь.

  Нерешённые жалобы хранятся до решения; решённые — `report_retention_days` настроек инстанса.
  """

  import Ecto.Query

  alias Kitsulan.{Error, Files, Instance, Repo, Snowflake}
  alias Kitsulan.Identity.User
  alias Kitsulan.Reports.{Evidence, Flows, Report, Review}

  @hour_s 3600
  @duplicate_s %{message: 365 * 86_400, user: 86_400, guild: 86_400}
  # Пределы Fluxer (`ReportService`): за час.
  @reporter_max 100
  @message_max 20
  @channel_max 30
  @guild_max 50

  @doc "Адрес правил инстанса для форм — nil, если не задан."
  @spec rules_url(Instance.Settings.t()) :: String.t() | nil
  def rules_url(settings \\ Instance.settings()) do
    case settings.rules_url do
      "" -> nil
      url -> url
    end
  end

  @doc "Форма жалобы на `target` на языке `locale` — с правилами и именем инстанса."
  @spec flow(Flows.target(), String.t()) :: map()
  def flow(target, locale) do
    settings = Instance.settings()
    Flows.flow(target, locale, rules_url(settings), settings.name)
  end

  @doc """
  Подать жалобу. `target` — цель (`t:Kitsulan.Reports.Evidence.target/0`), `steps` — пройденный путь по
  форме версии `revision_hash`, `locale` — язык формы. Повтор срочной жалобы — прежняя жалоба.
  """
  @spec submit(non_neg_integer(), Evidence.target(), String.t(), [Flows.step()], String.t()) ::
          {:ok, Report.t()} | {:error, Error.t()}
  def submit(reporter_id, {kind, _} = target, revision_hash, steps, locale) do
    with {:ok, answers} <- Flows.resolve(kind, revision_hash, steps, rules_url()),
         {:ok, gathered} <- Evidence.gather(reporter_id, target),
         :ok <- admit(reporter_id, gathered, answers.urgent) do
      {evidence, files} = Evidence.keep_files(gathered.evidence)

      report = %Report{
        id: Snowflake.next_id(),
        target: gathered.target,
        reporter_id: reporter_id,
        reported_user_id: gathered.reported_user_id,
        guild_id: gathered.guild_id,
        channel_id: gathered.channel_id,
        message_id: gathered.message_id,
        invite_code: gathered.invite_code,
        reason: answers.reason,
        urgent: answers.urgent,
        revision_hash: revision_hash,
        locale: Flows.locale(locale),
        steps: answers.steps,
        evidence: evidence,
        files: files
      }

      Repo.transaction(fn ->
        # Строка пожаловавшегося — замок: повтор и пределы не разойдутся у одновременных подач.
        # `NO KEY UPDATE` не мешает ссылкам на него из других таблиц.
        Repo.one!(
          from u in User, where: u.id == ^reporter_id, lock: "FOR NO KEY UPDATE", select: 1
        )

        case admit(reporter_id, gathered, answers.urgent) do
          :ok -> Repo.insert!(report)
          {:ok, existing} -> {:existing, existing}
          {:error, error} -> Repo.rollback(error)
        end
      end)
      |> case do
        {:ok, %Report{} = report} ->
          Review.changed()
          {:ok, report}

        {:ok, {:existing, existing}} ->
          release(files)
          {:ok, existing}

        {:error, error} ->
          release(files)
          {:error, error}
      end
    end
  end

  # Повтор и пределы: `:ok` — можно; `{:ok, прежняя}` — повтор срочной жалобы.
  defp admit(reporter_id, gathered, urgent?) do
    case duplicate(reporter_id, gathered) do
      %Report{} = existing when urgent? ->
        {:ok, existing}

      %Report{} ->
        {:error, Error.new(:already_exists, "вы уже жаловались на это", reason: :report_exists)}

      nil when urgent? ->
        :ok

      nil ->
        limits(reporter_id, gathered)
    end
  end

  defp duplicate(reporter_id, %{target: target} = gathered) do
    since = DateTime.add(DateTime.utc_now(), -Map.fetch!(@duplicate_s, target))

    from(r in Report,
      where: r.reporter_id == ^reporter_id and r.target == ^target and r.inserted_at > ^since,
      order_by: [desc: r.id],
      limit: 1
    )
    |> same_target(gathered)
    |> Repo.one()
  end

  defp same_target(query, %{target: :message, message_id: id}),
    do: where(query, [r], r.message_id == ^id)

  defp same_target(query, %{target: :user, reported_user_id: id}),
    do: where(query, [r], r.reported_user_id == ^id)

  defp same_target(query, %{target: :guild, guild_id: id}),
    do: where(query, [r], r.guild_id == ^id)

  # Пределы Fluxer за час; срочные жалобы не считаются.
  defp limits(reporter_id, gathered) do
    since = DateTime.add(DateTime.utc_now(), -@hour_s)
    counted = from(r in Report, where: r.inserted_at > ^since and not r.urgent)
    mine = where(counted, [r], r.reporter_id == ^reporter_id)

    checks =
      [{mine, @reporter_max}] ++
        case gathered do
          %{target: :message} ->
            [
              {where(counted, [r], r.message_id == ^gathered.message_id), @message_max},
              {where(mine, [r], r.target == :message and r.channel_id == ^gathered.channel_id),
               @channel_max}
            ] ++
              if gathered.guild_id,
                do: [
                  {where(mine, [r], r.target == :message and r.guild_id == ^gathered.guild_id),
                   @guild_max}
                ],
                else: []

          _ ->
            []
        end

    Enum.reduce_while(checks, :ok, fn {query, max}, :ok ->
      case limited(query, max) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # Исчерпан, если в окне уже `max` жалоб; повторить — когда `max`-я с конца выйдет из окна.
  defp limited(query, max) do
    oldest =
      Repo.one(
        from r in query,
          order_by: [desc: r.inserted_at],
          offset: ^(max - 1),
          limit: 1,
          select: r.inserted_at
      )

    case oldest do
      nil ->
        :ok

      at ->
        retry_after_ms =
          max(DateTime.diff(DateTime.add(at, @hour_s), DateTime.utc_now(), :millisecond), 1000)

        {:error,
         Error.new(:rate_limited, "слишком много жалоб, повторите позже",
           reason: :too_frequent,
           retry_after_ms: retry_after_ms,
           rate_limit_scope: :command
         )}
    end
  end

  defp release([]), do: :ok

  defp release(files) do
    {:ok, :ok} = Repo.transaction(fn -> Files.release!(files) end)
    :ok
  end
end
