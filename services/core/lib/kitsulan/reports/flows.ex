defmodule Kitsulan.Reports.Flows do
  @moduledoc """
  Формы жалоб (паритет 2.4, Р365) — перенос форм Fluxer (`fluxer_api/src/api/report/flows`,
  Copyright © Fluxer Platform AB и участники Fluxer, AGPL-3.0-or-later). Экраны, пояснения, начала
  форм, каталог причин и тексты на английском и русском лежат в `priv/reports/` — их выгружает из
  исходников Fluxer `tools/report-flows/extract.mjs`; модуль читает их при сборке.

  Форма — экраны трёх видов: **выбор** (вариант ведёт к экрану, к подаче жалобы с причиной, к концу
  без жалобы или к ссылке), **список отметок** (не меньше `min_checked`, дальше — экран или подача) и
  **пояснение** (дальше — следующий экран; варианты — только ссылки). Варианты собирает
  `Kitsulan.Reports.FlowCompiler`: ссылка на правила инстанса (`rules_url`) есть, если её задал
  администратор, и тогда же меняется версия формы.

  Тексты — шаблоны с одним полем `{product_name}`: его заменяет имя инстанса. Нет перевода — английский.

  Ответы проверяются повтором пути (`resolve/4`, `findInvalidStep` Fluxer): шаг за шагом от начального
  экрана, путь кончается подачей. Причина — причина первого отмеченного пункта, у которого она есть,
  иначе — причина подачи. Срочная — поданная с экрана срочной жалобы или с причиной высшего приоритета
  (у сообщества — и «самоповреждение»). Путь не по форме: версия нынешняя — неверный шаг, устаревшая —
  форма изменилась, открыть заново.
  """

  alias Kitsulan.Error
  alias Kitsulan.Reports.FlowCompiler

  @priv Path.expand("../../../priv/reports", __DIR__)
  @flows_path Path.join(@priv, "flows.json")
  @copy_paths %{
    "en-US" => Path.join(@priv, "copy.en-US.json"),
    "ru" => Path.join(@priv, "copy.ru.json")
  }

  @external_resource @flows_path
  for {_locale, path} <- @copy_paths, do: @external_resource(path)

  @library @flows_path |> File.read!() |> Jason.decode!()
  @copy Map.new(@copy_paths, fn {locale, path} ->
          {locale, path |> File.read!() |> Jason.decode!() |> Map.fetch!("messages")}
        end)

  @targets [:message, :user, :guild]
  @variants for target <- @targets,
                guidelines? <- [false, true],
                into: %{},
                do:
                  {{target, guidelines?}, FlowCompiler.build(@library, "#{target}", guidelines?)}

  @screens Map.new(@library["screens"], &{&1["id"], &1})
  @reasons Map.new(@library["reasons"], &{&1["key"], &1})
  @reason_keys Enum.map(@library["reasons"], & &1["key"])

  @default_locale "en-US"
  @crisis_lines_url "https://befrienders.org"
  @max_steps 16
  @max_items 32
  @max_revision 64

  @typedoc "На что жалоба."
  @type target :: :message | :user | :guild

  @typedoc "Шаг пути, как его прислал клиент: выбор — `option_id`, отметки — `item_ids`, пояснение — ничего."
  @type step :: %{
          screen_id: String.t(),
          option_id: String.t() | nil,
          item_ids: [String.t()] | nil
        }

  @typedoc "Проверенный путь: причина, срочность и шаги для хранения (строковые ключи)."
  @type answers :: %{reason: String.t(), urgent: boolean(), steps: [map()]}

  @typedoc "Куда ведёт вариант формы."
  @type outcome ::
          {:screen, String.t()}
          | {:submit, String.t()}
          | {:end, String.t() | nil}
          | {:link, String.t()}

  @doc "Виды целей жалобы."
  @spec targets() :: [target()]
  def targets, do: @targets

  # --- Форма для клиента ---

  @doc """
  Форма жалобы на `target` на языке `locale` (`ru…` — русский, иначе английский). `rules_url` — адрес
  правил инстанса или nil; `product_name` — имя инстанса для текстов.
  """
  @spec flow(target(), String.t(), String.t() | nil, String.t()) :: map()
  def flow(target, locale, rules_url, product_name) do
    variant = variant(target, rules_url)
    locale = locale(locale)
    render = &text(&1, locale, product_name)

    %{
      target: target,
      revision_hash: variant.revision,
      locale: locale,
      start_screen_id: variant.start,
      guidelines_url: rules_url,
      screens: Enum.map(variant.order, &render_screen(variant.screens[&1], render, rules_url)),
      notices:
        Enum.map(
          variant.notices,
          &%{id: &1["id"], title: render.(&1["title"]), body: render.(&1["body"])}
        )
    }
  end

  defp render_screen(screen, render, rules_url) do
    %{
      id: screen.id,
      title: render.(screen.title),
      subtitle: screen.subtitle && render.(screen.subtitle),
      urgent: screen.urgent,
      options:
        Enum.map(
          screen.options,
          &%{
            id: &1["id"],
            label: render.(&1["label"]),
            outcome: outcome(&1["outcome"], rules_url)
          }
        ),
      checklist: screen.checklist && render_checklist(screen.checklist, render, rules_url),
      next_screen_id: screen.next
    }
  end

  defp render_checklist(checklist, render, rules_url) do
    %{
      items:
        Enum.map(
          checklist["items"],
          &%{
            id: &1["id"],
            label: render.(&1["label"]),
            description: &1["description"] && render.(&1["description"])
          }
        ),
      min_checked: checklist["min_checked"],
      outcome: outcome(checklist["outcome"], rules_url)
    }
  end

  defp outcome(%{"type" => "screen", "screen_id" => id}, _rules_url), do: {:screen, id}
  defp outcome(%{"type" => "submit", "reason" => reason}, _rules_url), do: {:submit, reason}
  defp outcome(%{"type" => "end"} = outcome, _rules_url), do: {:end, outcome["notice_id"]}
  defp outcome(%{"type" => "link", "link" => "crisis_lines"}, _), do: {:link, @crisis_lines_url}
  defp outcome(%{"type" => "link", "link" => "guidelines"}, rules_url), do: {:link, rules_url}

  @doc "Язык текстов: `ru` для `ru…`, иначе `en-US`."
  @spec locale(String.t() | nil) :: String.t()
  def locale("ru" <> _), do: "ru"
  def locale(_), do: @default_locale

  @doc "Текст по ключу на языке `locale` с именем инстанса; нет перевода — английский, нет и его — ключ."
  @spec text(String.t(), String.t(), String.t()) :: String.t()
  def text(key, locale, product_name) do
    (@copy[locale][key] || @copy[@default_locale][key] || key)
    |> String.replace("{product_name}", product_name)
  end

  @doc "Версия формы."
  @spec revision(target(), String.t() | nil) :: String.t()
  def revision(target, rules_url), do: variant(target, rules_url).revision

  @doc false
  # Вариант целиком — для теста, сверяющего сборку с компилятором Fluxer.
  @spec variant(target(), String.t() | nil) :: FlowCompiler.variant()
  def variant(target, rules_url), do: Map.fetch!(@variants, {target, rules_url != nil})

  # --- Проверка ответов ---

  @doc """
  Проверить пройденный путь по форме: `{:ok, answers}` — причина, срочность и шаги для хранения.
  Пределы запроса — от 1 до #{@max_steps} шагов, по #{@max_items} отметок, версия до #{@max_revision}
  знаков (INVALID_ARGUMENT). Неверный шаг при нынешней версии — INVALID_ARGUMENT у поля
  `steps.<номер>`, при устаревшей — CONFLICT (`report_flow_outdated`).
  """
  @spec resolve(target(), String.t(), [step()], String.t() | nil) ::
          {:ok, answers()} | {:error, Error.t()}
  def resolve(target, revision_hash, steps, rules_url) do
    with :ok <- check_request(revision_hash, steps) do
      variant = variant(target, rules_url)

      case replay(variant, steps, variant.start, 0, nil, []) do
        {:ok, reason, urgent_screen?, records} ->
          {:ok, %{reason: reason, urgent: urgent_screen? or urgent?(reason), steps: records}}

        {:invalid, index} when revision_hash == variant.revision ->
          {:error,
           Error.invalid("steps.#{index}", "шаг не по форме жалобы", reason: :unknown_value)}

        {:invalid, _index} ->
          {:error,
           Error.new(:conflict, "форма жалобы изменилась: откройте её заново",
             reason: :report_flow_outdated
           )}
      end
    end
  end

  defp check_request(revision_hash, steps) do
    cond do
      String.length(revision_hash) > @max_revision ->
        {:error,
         Error.invalid("revision_hash", "версия формы — до #{@max_revision} знаков",
           reason: :too_long,
           params: %{max: @max_revision, unit: :chars}
         )}

      steps == [] ->
        {:error, Error.invalid("steps", "путь по форме пуст", reason: :required)}

      length(steps) > @max_steps ->
        {:error,
         Error.invalid("steps", "не больше #{@max_steps} шагов",
           reason: :too_many,
           params: %{max: @max_steps}
         )}

      index = Enum.find_index(steps, &(length(&1.item_ids || []) > @max_items)) ->
        {:error,
         Error.invalid("steps.#{index}.item_ids", "не больше #{@max_items} отметок",
           reason: :too_many,
           params: %{max: @max_items}
         )}

      true ->
        :ok
    end
  end

  # Повтор пути — `findInvalidStep` Fluxer. `expected` — экран, которого ждёт следующий шаг; после
  # подачи шагов быть не должно. Путь кончился без подачи — неверен последний шаг.
  defp replay(_variant, [], {:submitted, reason, urgent?}, _index, item_reason, records),
    do: {:ok, item_reason || reason, urgent?, Enum.reverse(records)}

  defp replay(_variant, [], _expected, index, _item_reason, _records),
    do: {:invalid, max(index - 1, 0)}

  defp replay(variant, [step | rest], expected, index, item_reason, records)
       when is_binary(expected) and step.screen_id == expected do
    screen = variant.screens[expected]

    case take(screen, step) do
      {:ok, outcome, record, step_reason} ->
        item_reason = item_reason || step_reason
        records = [record | records]

        case outcome do
          %{"type" => "screen", "screen_id" => next} ->
            replay(variant, rest, next, index + 1, item_reason, records)

          %{"type" => "submit", "reason" => reason} ->
            replay(
              variant,
              rest,
              {:submitted, reason, screen.urgent},
              index + 1,
              item_reason,
              records
            )

          _end_or_link ->
            {:invalid, index}
        end

      :invalid ->
        {:invalid, index}
    end
  end

  defp replay(_variant, _steps, _expected, index, _item_reason, _records), do: {:invalid, index}

  # Шаг на экране: `{:ok, исход, запись шага, причина отмеченного пункта}` или `:invalid`.
  defp take(%{kind: "choice"} = screen, %{option_id: id, item_ids: nil} = step)
       when is_binary(id) do
    case Enum.find(screen.options, &(&1["id"] == id)) do
      nil -> :invalid
      option -> {:ok, option["outcome"], %{"screen_id" => step.screen_id, "option_id" => id}, nil}
    end
  end

  defp take(%{kind: "checklist"} = screen, %{option_id: nil, item_ids: ids} = step)
       when is_list(ids) do
    %{"items" => items, "min_checked" => min, "outcome" => outcome} = screen.checklist
    chosen = MapSet.new(ids)
    known = Enum.filter(items, &MapSet.member?(chosen, &1["id"]))

    if MapSet.size(chosen) == length(ids) and length(known) == length(ids) and
         length(known) >= min do
      {:ok, outcome, %{"screen_id" => step.screen_id, "item_ids" => Enum.map(known, & &1["id"])},
       Enum.find_value(known, & &1["reason"])}
    else
      :invalid
    end
  end

  defp take(%{kind: "info", next: next}, %{option_id: nil, item_ids: nil} = step)
       when is_binary(next),
       do:
         {:ok, %{"type" => "screen", "screen_id" => next}, %{"screen_id" => step.screen_id}, nil}

  defp take(_screen, _step), do: :invalid

  # --- Причины ---

  @doc "Ключи причин — в порядке каталога Fluxer."
  @spec reasons() :: [String.t()]
  def reasons, do: @reason_keys

  @doc "Причина каталога: английское название, высший ли приоритет, категории Fluxer по целям."
  @spec reason(String.t()) :: map() | nil
  def reason(key), do: @reasons[key]

  @doc "Срочная причина — `isUrgentReportReason` Fluxer: высшего приоритета или «самоповреждение» у сообщества."
  @spec urgent?(String.t()) :: boolean()
  def urgent?(key) do
    case @reasons[key] do
      %{"highest_priority" => true} -> true
      %{"guild" => "self_harm"} -> true
      _ -> false
    end
  end

  # --- Для администратора ---

  @doc """
  Пройденный путь словами — `describeReportFlowAnswers` Fluxer: заголовок экрана, выбранный вариант,
  отмеченные пункты. Экрана или варианта в форме уже нет — их id.
  """
  @spec describe([map()], String.t(), String.t()) :: [map()]
  def describe(steps, locale, product_name) do
    render = &text(&1, locale, product_name)

    Enum.map(steps, fn step ->
      screen = @screens[step["screen_id"]]

      %{
        screen_id: step["screen_id"],
        screen_title: if(screen, do: render.(screen["title"]), else: step["screen_id"]),
        option: step["option_id"] && option_label(screen, step["option_id"], render),
        items: Enum.map(step["item_ids"] || [], &item_label(screen, &1, render))
      }
    end)
  end

  defp option_label(screen, id, render) do
    case screen && Enum.find(screen["options"] || [], &(&1["id"] == id)) do
      %{"label" => label} -> render.(label)
      _ -> id
    end
  end

  defp item_label(screen, id, render) do
    items = (screen && screen["checklist"] && screen["checklist"]["items"]) || []

    case Enum.find(items, &(&1["id"] == id)) do
      %{"label" => label} -> render.(label)
      _ -> id
    end
  end
end
