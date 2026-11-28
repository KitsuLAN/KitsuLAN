defmodule Kitsulan.Home do
  @moduledoc """
  Главная инстанса (Ш5.4а, Р110–Р121) — поток инстанса «версия + снимок»
  (Р112): одна строка с версией и страницей целиком. Правит только
  администратор инстанса (Р113) — страницу целиком против версии, которую он
  правил. Новая версия расходится всем сессиям по теме `"instance"`.
  """

  import Ecto.Query

  alias Kitsulan.{Audit, Error, Guilds, Pages, Repo}
  alias Kitsulan.Home.Row
  alias Kitsulan.Page.V1, as: P

  @topic "instance"

  @doc "Тема PubSub потока инстанса: `{:instance_home, версия, страница}`."
  def topic, do: @topic

  @doc "Текущие версия и страница; пока главную не задали — `{0, пустая}`."
  @spec current() :: {non_neg_integer(), P.Page.t()}
  def current do
    case Repo.get(Row, 1) do
      nil -> {0, %P.Page{}}
      row -> {row.version, P.Page.decode(row.page)}
    end
  end

  @doc """
  Заменить страницу. `expected_version` — версия, которую правил
  администратор: другая — `{:conflict, версия, страница}`. `own_host` — домен
  инстанса: встраивать страницы с него нельзя (Р118). Сохранение — в журнал инстанса (Р149, П6).
  """
  @spec update(non_neg_integer(), non_neg_integer(), P.Page.t(), String.t()) ::
          {:ok, non_neg_integer(), P.Page.t()}
          | {:conflict, non_neg_integer(), P.Page.t()}
          | {:error, Error.t()}
  def update(actor_id, expected_version, %P.Page{} = page, own_host) do
    with {:ok, page} <- Pages.check(page, :home, actor_id: actor_id, own_host: own_host) do
      Repo.transaction(fn ->
        row = locked_row()

        if row.version != expected_version,
          do: Repo.rollback({:conflict, row.version, P.Page.decode(row.page)})

        version = row.version + 1

        row
        |> Ecto.Changeset.change(
          version: version,
          page: P.Page.encode(page),
          updated_by: actor_id
        )
        |> Repo.update!()

        Audit.instance!({:rpc, actor_id}, %{
          kind: "instance.home_save",
          target_kind: "instance_home",
          changes: %{"version" => [row.version, version]}
        })

        version
      end)
      |> case do
        {:ok, version} ->
          Phoenix.PubSub.broadcast(Kitsulan.PubSub, @topic, {:instance_home, version, page})
          {:ok, version, page}

        {:error, {:conflict, version, current}} ->
          {:conflict, version, current}
      end
    end
  end

  @doc """
  Карточки закреплённых сообществ для `actor` — по порядку страницы.
  Сообщества, которых больше нет, пропускаются. Данные — из памяти процессов
  сообществ, поэтому серверного кеша нет: клиент спрашивает раз в
  `refresh_after_ms`.
  """
  @spec live(non_neg_integer()) :: [map()]
  def live(actor_id) do
    {_version, page} = current()

    for guild_id <- Pages.pinned_ids(page),
        {:ok, card} <- [Guilds.home_card(guild_id, actor_id)],
        do: card
  end

  @doc "Вступить в сообщество, закреплённое на главной (Р114)."
  @spec join(non_neg_integer(), non_neg_integer()) :: {:ok, term()} | {:error, Error.t()}
  def join(actor_id, guild_id) do
    {_version, page} = current()

    if guild_id in Pages.pinned_ids(page),
      do: Guilds.join_from_home(guild_id, actor_id),
      else: {:error, Error.new(:not_found, "сообщество не закреплено на главной")}
  end

  # Строка под блокировкой; первая правка её создаёт (версия 0, пустая страница).
  defp locked_row do
    Repo.insert!(%Row{id: 1, version: 0, page: P.Page.encode(%P.Page{})},
      on_conflict: :nothing
    )

    Repo.one!(from r in Row, where: r.id == 1, lock: "FOR UPDATE")
  end
end
