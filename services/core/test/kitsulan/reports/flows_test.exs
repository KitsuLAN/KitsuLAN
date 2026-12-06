defmodule Kitsulan.Reports.FlowsTest do
  @moduledoc "Р365: формы жалоб — сборка как у Fluxer, тексты, повтор пути, причина и срочность."
  use ExUnit.Case, async: true

  alias Kitsulan.Reports.Flows

  @fixture Path.expand("../../fixtures/report_flows.json", __DIR__)
  @rules "https://example.org/rules"

  defp step(screen, option), do: %{screen_id: screen, option_id: option, item_ids: nil}
  defp items(screen, ids), do: %{screen_id: screen, option_id: nil, item_ids: ids}
  defp info(screen), do: %{screen_id: screen, option_id: nil, item_ids: nil}

  defp resolve(target, steps, opts \\ []) do
    rules = Keyword.get(opts, :rules)
    revision = Keyword.get(opts, :revision, Flows.revision(target, rules))
    Flows.resolve(target, revision, steps, rules)
  end

  test "варианты совпадают с собранными компилятором Fluxer: версия, экраны, варианты, пояснения" do
    %{"variants" => variants} = @fixture |> File.read!() |> Jason.decode!()
    assert length(variants) == 6

    for expected <- variants do
      target = String.to_existing_atom(expected["target"])
      variant = Flows.variant(target, if(expected["guidelines_linked"], do: @rules))

      assert variant.revision == expected["revision_hash"]
      assert variant.start == expected["start_screen_id"]
      assert variant.order == Enum.map(expected["screens"], & &1["id"])

      for %{"id" => id} = screen <- expected["screens"] do
        mine = variant.screens[id]
        assert mine.kind == screen["kind"], id
        assert mine.subtitle == screen["subtitle"], id
        assert Enum.map(mine.options, & &1["id"]) == screen["options"], id
      end

      assert Enum.map(variant.notices, & &1["id"]) == expected["notices"]
    end
  end

  test "форма: язык, имя инстанса, ссылка на правила, ссылки на линии помощи" do
    flow = Flows.flow(:user, "ru-RU", nil, "Нора")
    assert flow.locale == "ru"
    assert flow.guidelines_url == nil
    assert flow.start_screen_id == "user_start"

    start = Enum.find(flow.screens, &(&1.id == "user_start"))
    refute Enum.any?(start.options, &(&1.id == "learn_more"))

    linked = Flows.flow(:user, "en", @rules, "Нора")
    assert linked.locale == "en-US"
    assert linked.revision_hash != flow.revision_hash
    start = Enum.find(linked.screens, &(&1.id == "user_start"))
    learn_more = Enum.find(start.options, &(&1.id == "learn_more"))
    assert learn_more.outcome == {:link, @rules}
    assert learn_more.label =~ "Нора"
    refute learn_more.label =~ "{product_name}"

    self_harm =
      Enum.find(Flows.flow(:message, "ru", nil, "Нора").screens, &(&1.id == "self_harm"))

    assert self_harm.urgent
    assert {:link, "https://befrienders.org"} in Enum.map(self_harm.options, & &1.outcome)

    # Справки Fluxer об авторских правах у своего инстанса нет ни в одной форме.
    for target <- Flows.targets(),
        rules <- [nil, @rules],
        screen <- Flows.flow(target, "ru", rules, "Нора").screens,
        option <- screen.options do
      refute match?({:link, "https://fluxer.com" <> _}, option.outcome)
    end
  end

  test "нет перевода — английский; нет ключа — сам ключ" do
    assert Flows.text("report_flow.label.spam", "ru", "Нора") !=
             Flows.text("report_flow.label.spam", "en-US", "Нора")

    assert Flows.text("report_flow.label.adult_content_no_gate", "ru", "Нора") ==
             Flows.text("report_flow.label.adult_content_no_gate", "en-US", "Нора")

    assert Flows.text("report_flow.нет", "ru", "Нора") == "report_flow.нет"
  end

  test "путь до подачи: причина варианта, не срочная" do
    assert {:ok,
            %{
              reason: "spam",
              urgent: false,
              steps: [%{"screen_id" => "root_message", "option_id" => "spam"}]
            }} =
             resolve(:message, [step("root_message", "spam")])
  end

  test "срочная: подача с экрана срочной жалобы" do
    steps = [
      step("root_message", "abuse"),
      step("abuse", "threat"),
      step("threat", "violent_threat")
    ]

    assert {:ok, %{reason: "violent_threat", urgent: true}} = resolve(:message, steps)
  end

  test "отметки: причина первого пункта с причиной важнее причины подачи" do
    assert {:ok, %{reason: "doxxing", urgent: false}} =
             resolve(:message, [
               step("root_message", "private_info"),
               items("private_info", ["email"])
             ])

    assert {:ok, %{reason: "intimate_image_abuse", urgent: true, steps: [_, record]}} =
             resolve(:message, [
               step("root_message", "private_info"),
               items("private_info", ["intimate_photo", "email"])
             ])

    # Пункты — в порядке формы.
    assert record == %{"screen_id" => "private_info", "item_ids" => ["email", "intimate_photo"]}
  end

  test "пояснение — шаг без ответа; путь человека и сообщества" do
    steps = [
      step("user_start", "profile"),
      items("profile_parts", ["profile_text"]),
      step("root_user", "something_else"),
      step("something_else_user", "self_harm"),
      info("crisis_support"),
      step("self_harm_profile", "worried")
    ]

    assert {:ok, %{reason: "wellbeing_concern", urgent: true}} = resolve(:user, steps)

    steps = [
      items("community_parts", ["name"]),
      step("root_guild", "spam"),
      step("spam_kind_guild", "spam_messages")
    ]

    assert {:ok, %{reason: "spam", urgent: false}} = resolve(:guild, steps)
  end

  test "неверный шаг при нынешней версии — номер шага; при устаревшей — форма изменилась" do
    for {steps, index} <- [
          {[step("abuse", "threat")], 0},
          {[step("root_message", "nope")], 0},
          {[step("root_message", "abuse"), step("abuse", "threat")], 1},
          {[step("root_message", "spam"), step("root_message", "spam")], 1},
          # Конец без жалобы — не подача.
          {[step("root_message", "dislike")], 0},
          {[step("root_message", "private_info"), items("private_info", [])], 1},
          {[step("root_message", "private_info"), items("private_info", ["email", "email"])], 1},
          {[step("root_message", "private_info"), items("private_info", ["nope"])], 1},
          {[step("root_message", "private_info"), step("private_info", "email")], 1},
          {[%{step("root_message", "spam") | item_ids: ["spam"]}], 0}
        ] do
      field = "steps.#{index}"

      assert {:error,
              %{
                code: :invalid_argument,
                field_violations: [%{field: ^field, reason: :unknown_value}]
              }} =
               resolve(:message, steps),
             inspect(steps)
    end

    assert {:error, %{code: :conflict, reason: :report_flow_outdated}} =
             resolve(:message, [step("abuse", "threat")], revision: "0000000000000000")

    # Путь верен и по нынешней форме — принимается и со старой версией.
    assert {:ok, %{reason: "spam"}} =
             resolve(:message, [step("root_message", "spam")], revision: "0000000000000000")

    # Ссылка на правила появилась — у человека новая версия; путь без неё всё ещё годен.
    steps = [
      step("user_start", "profile"),
      items("profile_parts", ["name"]),
      step("root_user", "spam"),
      step("spam_profile", "fake_account")
    ]

    assert {:ok, %{reason: "fake_account"}} =
             resolve(:user, steps, rules: @rules, revision: Flows.revision(:user, nil))
  end

  test "пределы запроса" do
    assert {:error, %{field_violations: [%{field: "steps", reason: :required}]}} =
             resolve(:message, [])

    assert {:error, %{field_violations: [%{field: "steps", reason: :too_many}]}} =
             resolve(:message, List.duplicate(step("root_message", "spam"), 17))

    assert {:error, %{field_violations: [%{field: "steps.0.item_ids", reason: :too_many}]}} =
             resolve(:message, [items("private_info", Enum.map(1..33, &"i#{&1}"))])

    assert {:error, %{field_violations: [%{field: "revision_hash", reason: :too_long}]}} =
             resolve(:message, [step("root_message", "spam")],
               revision: String.duplicate("a", 65)
             )
  end

  test "причины: каталог Fluxer и срочность" do
    assert length(Flows.reasons()) == 57
    assert Flows.urgent?("csam")
    assert Flows.urgent?("self_harm_promotion")
    refute Flows.urgent?("spam")
    refute Flows.urgent?("неизвестная")
    assert %{"label" => "Spam"} = Flows.reason("spam")
  end

  test "путь словами для администратора" do
    steps = [
      %{"screen_id" => "root_message", "option_id" => "private_info"},
      %{"screen_id" => "private_info", "item_ids" => ["email", "gone"]},
      %{"screen_id" => "gone_screen", "option_id" => "x"}
    ]

    assert [first, second, third] = Flows.describe(steps, "ru", "Нора")
    assert first.screen_title == Flows.text("report_flow.screen.root_message.title", "ru", "Нора")
    assert first.option == Flows.text("report_flow.label.private_info", "ru", "Нора")
    assert second.option == nil
    assert second.items == [Flows.text("report_flow.label.email", "ru", "Нора"), "gone"]
    assert %{screen_title: "gone_screen", option: "x", items: []} = third
  end
end
