defmodule Kitsulan.Messages.SnowflakeFallbackTest do
  # Запасной генератор базы (Р313): одна строка на инстанс — тесты по очереди.
  use Kitsulan.DataCase, async: false

  # Проверяет внутренние функции базы (выдача id, запасной генератор): рабочей роли они недоступны —
  # их зовут функции потока от владельца (Р314).
  @moduletag :owner

  alias Kitsulan.Snowflake

  @node Snowflake.fallback_node()

  defp after_(floor) do
    %{rows: [[id]]} = Repo.query!("SELECT snowflake_fallback_after($1)", [floor])
    id
  end

  defp issue(channel_id, candidate) do
    %{rows: [[id, pts]]} =
      Repo.query!("SELECT * FROM channel_issue_message_id($1, $2)", [channel_id, candidate])

    {id, pts}
  end

  defp channel do
    id = Snowflake.next_id()
    Repo.query!("INSERT INTO channels (id, kind, inserted_at) VALUES ($1, 1, now())", [id])
    id
  end

  defp now_ms, do: System.os_time(:millisecond)

  test "следующий id базы: узел 1023, больше заданного" do
    ms = now_ms()

    # Чужой узел в той же миллисекунде — 1023 больше любого номера узла ядра.
    assert after_(Snowflake.compose(ms, 3, 4095)) == Snowflake.compose(ms, @node, 0)

    # Свой id — следующий счётчик; счётчик кончился — следующая миллисекунда.
    assert after_(Snowflake.compose(ms, @node, 9)) == Snowflake.compose(ms, @node, 10)
    assert after_(Snowflake.compose(ms, @node, 4095)) == Snowflake.compose(ms + 1, @node, 0)
  end

  test "кандидат ядра больше последнего выданного — он и есть id" do
    channel = channel()
    first = Snowflake.compose(now_ms(), 0, 1)
    second = Snowflake.compose(now_ms(), 0, 2)

    assert issue(channel, first) == {first, 1}
    assert issue(channel, second) == {second, 2}
  end

  test "узел отстал от канала — id базы позже последнего; два канала в одну миллисекунду — разные id" do
    ahead = Snowflake.compose(now_ms() + 60_000, 3, 4095)
    late = Snowflake.compose(now_ms(), 0, 0)
    [a, b] = for _ <- 1..2, do: channel()

    for channel <- [a, b] do
      {^late, 1} = issue(channel, late)

      Repo.query!("UPDATE channel_states SET last_issued_id = $1 WHERE channel_id = $2", [
        ahead,
        channel
      ])
    end

    {id_a, 2} = issue(a, late + 1)
    {id_b, 2} = issue(b, late + 2)

    assert id_a == Snowflake.compose(Snowflake.parse(ahead).unix_ms, @node, 0)
    assert id_b == id_a + 1

    %{rows: [[last_a, issued_a]]} =
      Repo.query!(
        "SELECT last_message_id, last_issued_id FROM channel_states WHERE channel_id = $1",
        [a]
      )

    assert {last_a, issued_a} == {id_a, id_a}
  end

  test "без отставания id базы — по её часам" do
    id = Repo.query!("SELECT snowflake_fallback_next(0)").rows |> hd() |> hd()
    %{node: @node, unix_ms: ms} = Snowflake.parse(id)
    assert abs(ms - now_ms()) < 5_000
  end
end
