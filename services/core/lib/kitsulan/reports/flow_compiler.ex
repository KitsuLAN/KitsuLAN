defmodule Kitsulan.Reports.FlowCompiler do
  @moduledoc """
  Сборка вариантов форм жалоб (Р365) — перенос `ReportFlowCompiler` Fluxer
  (`fluxer_api/src/api/report/flows`, Copyright © Fluxer Platform AB и участники Fluxer,
  AGPL-3.0-or-later). Зовёт его `Kitsulan.Reports.Flows` при сборке ядра.

  Вариант — обход в ширину от начального экрана формы: экран входит один раз, варианты чужой
  поверхности и недоступные ссылки отброшены. У KitsuLAN поверхность всегда `in_app` (страницы DSA нет,
  Р358) и инстанс свой (`selfHosted`): ссылки на справку Fluxer об авторских правах нет, подзаголовки —
  вариант для своего инстанса. Ссылка на правила — если она есть (`guidelines?`).

  Версия — первые 16 hex SHA-256 канонического описания варианта, порядок полей и значения как в
  `computeRevisionHash` Fluxer.
  """

  @surface "in_app"

  @typedoc "Экран варианта: вид, ключи текстов, оставшиеся варианты."
  @type screen :: %{
          id: String.t(),
          kind: String.t(),
          title: String.t(),
          subtitle: String.t() | nil,
          urgent: boolean(),
          options: [map()],
          checklist: map() | nil,
          next: String.t() | nil
        }

  @typedoc "Вариант формы: начало, экраны в порядке обхода, пояснения, версия."
  @type variant :: %{
          target: String.t(),
          start: String.t(),
          order: [String.t()],
          screens: %{String.t() => screen()},
          notices: [map()],
          revision: String.t()
        }

  @doc "Поверхность форм KitsuLAN."
  @spec surface() :: String.t()
  def surface, do: @surface

  @doc "Вариант формы цели `target` (`\"message\"`, `\"user\"`, `\"guild\"`) из данных `library` (`flows.json`)."
  @spec build(map(), String.t(), boolean()) :: variant()
  def build(library, target, guidelines?) do
    defs = Map.new(library["screens"], &{&1["id"], &1})
    start = library["flows"][target][@surface]
    {order, screens} = walk([start], [], %{}, defs, guidelines?)

    notice_ids =
      for id <- order,
          %{"type" => "end", "notice_id" => notice} <- outcomes(screens[id]),
          into: MapSet.new(),
          do: notice

    notices = Enum.filter(library["notices"], &MapSet.member?(notice_ids, &1["id"]))

    %{
      target: target,
      start: start,
      order: order,
      screens: screens,
      notices: notices,
      revision: revision(target, start, Enum.map(order, &screens[&1]), notices)
    }
  end

  # Обход в ширину: очередь растёт по мере обхода, экран — один раз.
  defp walk([], order, screens, _defs, _guidelines?), do: {Enum.reverse(order), screens}

  defp walk([id | rest], order, screens, defs, guidelines?) when is_map_key(screens, id),
    do: walk(rest, order, screens, defs, guidelines?)

  defp walk([id | rest], order, screens, defs, guidelines?) do
    def = Map.fetch!(defs, id)

    screen = %{
      id: id,
      kind: kind(def),
      title: def["title"],
      subtitle: subtitle(def),
      urgent: def["urgent"] == true,
      options: Enum.filter(def["options"] || [], &in_variant?(&1, guidelines?)),
      checklist: def["checklist"],
      next: def["next_screen_id"]
    }

    walk(rest ++ edges(screen), [id | order], Map.put(screens, id, screen), defs, guidelines?)
  end

  defp kind(%{"checklist" => checklist}) when is_map(checklist), do: "checklist"
  defp kind(%{"next_screen_id" => next}) when is_binary(next), do: "info"
  defp kind(_def), do: "choice"

  # Подзаголовок своего инстанса, если у экрана есть такой вариант (nil — без подзаголовка).
  defp subtitle(%{"subtitle_variants" => %{"self_hosted" => subtitle}}), do: subtitle
  defp subtitle(def), do: def["subtitle"]

  defp in_variant?(option, guidelines?) do
    option["surface"] in [nil, @surface] and
      case option["outcome"] do
        %{"type" => "link", "link" => link} -> link?(link, guidelines?)
        _ -> true
      end
  end

  defp link?("crisis_lines", _guidelines?), do: true
  defp link?("guidelines", guidelines?), do: guidelines?

  # Справка Fluxer об авторских правах — не для своего инстанса.
  defp link?("copyright", _guidelines?), do: false

  defp edges(screen) do
    for(%{"outcome" => %{"type" => "screen", "screen_id" => id}} <- screen.options, do: id) ++
      case screen.checklist do
        %{"outcome" => %{"type" => "screen", "screen_id" => id}} -> [id]
        _ -> []
      end ++ List.wrap(screen.next)
  end

  defp outcomes(screen) do
    Enum.map(screen.options, & &1["outcome"]) ++
      if(screen.checklist, do: [screen.checklist["outcome"]], else: [])
  end

  defp revision(target, start, screens, notices) do
    canonical =
      ordered(
        target: target,
        surface: @surface,
        start: start,
        screens: screens |> Enum.sort_by(& &1.id) |> Enum.map(&canonical_screen/1),
        notices: Enum.map(notices, &ordered(id: &1["id"], title: &1["title"], body: &1["body"]))
      )

    :crypto.hash(:sha256, Jason.encode!(canonical))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  defp canonical_screen(screen) do
    ordered(
      id: screen.id,
      kind: screen.kind,
      title: screen.title,
      subtitle: screen.subtitle,
      urgent: screen.urgent,
      next: screen.next,
      options:
        Enum.map(
          screen.options,
          &ordered(id: &1["id"], label: &1["label"], outcome: canonical_outcome(&1["outcome"]))
        ),
      checklist: screen.checklist && canonical_checklist(screen.checklist)
    )
  end

  defp canonical_checklist(checklist) do
    ordered(
      items:
        Enum.map(
          checklist["items"],
          &ordered(
            id: &1["id"],
            label: &1["label"],
            description: &1["description"],
            reason: &1["reason"]
          )
        ),
      min_checked: checklist["min_checked"],
      outcome: canonical_outcome(checklist["outcome"])
    )
  end

  defp canonical_outcome(%{"type" => "screen", "screen_id" => id}), do: "screen:" <> id
  defp canonical_outcome(%{"type" => "submit", "reason" => reason}), do: "submit:" <> reason
  defp canonical_outcome(%{"type" => "end", "notice_id" => id}), do: "end:" <> id
  defp canonical_outcome(%{"type" => "end"}), do: "end"
  defp canonical_outcome(%{"type" => "link", "link" => link}), do: "link:" <> link

  defp ordered(pairs), do: Jason.OrderedObject.new(pairs)
end
