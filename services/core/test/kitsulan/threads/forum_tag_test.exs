defmodule Kitsulan.Threads.ForumTagTest do
  use ExUnit.Case, async: true
  alias Kitsulan.Threads.ForumTag

  @open %ForumTag{id: 1, name: "Игра"}
  @mod %ForumTag{id: 2, name: "Решено", moderated: true}
  @tags [@open, @mod]

  test "порядок и id прежних тегов сохраняются при переименовании и добавлении" do
    new = %ForumTag{name: "  Кооператив  ", emoji_id: 7}
    renamed = %{@open | name: "Сбор"}

    assert {:ok, [a, ^renamed, b]} =
             ForumTag.prepare(@tags, [new, renamed, %ForumTag{name: "🎲"}], %{7 => true})

    assert a.name == "Кооператив"
    assert a.id > 0 and b.id > 0 and a.id != b.id
  end

  test "имена непустые и уникальные после обрезки, id чужого канала и повторы отклоняются" do
    for tags <- [
          [%ForumTag{name: " "}],
          [%ForumTag{name: String.duplicate("я", 51)}],
          [@open, %ForumTag{name: " Игра "}],
          [%{@open | id: 8}],
          [@open, %{@open | name: "Ещё"}]
        ] do
      assert {:error, %{code: :invalid_argument}} = ForumTag.prepare(@tags, tags, %{})
    end
  end

  test "не больше 20 тегов канала, не больше пяти у поста" do
    tags = for i <- 1..20, do: %ForumTag{id: i, name: to_string(i)}
    assert {:ok, ^tags} = ForumTag.prepare(tags, tags, %{})
    assert {:error, _} = ForumTag.prepare(tags, [%ForumTag{name: "21"} | tags], %{})
    assert {:ok, [1, 2, 3, 4, 5]} = ForumTag.resolve(tags, [], [1, 2, 3, 4, 5], true, false)
    assert {:error, _} = ForumTag.resolve(tags, [], [1, 2, 3, 4, 5, 6], false, true)
  end

  test "удалённый эмодзи можно оставить, но нельзя назначить заново или вместе с Unicode" do
    tag = %{@open | emoji_id: 7}
    assert {:ok, [^tag]} = ForumTag.prepare([tag], [tag], %{})
    assert {:error, _} = ForumTag.prepare(@tags, [tag], %{})
    assert {:error, _} = ForumTag.prepare(@tags, [%{tag | emoji_name: "🎮"}], %{7 => true})
  end

  test "автор может сохранить тег модератора, но не добавить или снять его" do
    assert {:ok, [2, 1]} = ForumTag.resolve(@tags, [2], [2, 1, 1], true, false)

    for {before, request} <- [{[], [2]}, {[2], [1]}] do
      assert {:error, %{code: :permission_denied}} =
               ForumTag.resolve(@tags, before, request, true, false)

      assert {:ok, ^request} = ForumTag.resolve(@tags, before, request, true, true)
    end
  end

  test "исчезнувшие теги старого поста отбрасываются, чужие отклоняются" do
    assert {:ok, [1]} = ForumTag.resolve(@tags, [9], [9, 1], true, false)
    assert {:error, _} = ForumTag.resolve(@tags, [], [9], false, true)
    assert {:error, _} = ForumTag.resolve(@tags, [9], [9], true, true)
  end

  test "обязательный тег и отсутствие доступного тега" do
    assert {:ok, []} = ForumTag.resolve(@tags, [], [], false, false)
    assert {:error, %{code: :invalid_argument}} = ForumTag.resolve(@tags, [], [], true, false)
    assert {:error, %{code: :permission_denied}} = ForumTag.resolve([@mod], [], [], true, false)
  end
end
