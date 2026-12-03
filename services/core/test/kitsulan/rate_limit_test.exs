defmodule Kitsulan.RateLimitTest do
  @moduledoc "Фиксированное окно `hit/3`: предел за окно и срок ожидания не длиннее окна."
  use ExUnit.Case, async: true

  alias Kitsulan.RateLimit

  test "в окне — не больше предела; ждать — не дольше окна" do
    # Монотонное время BEAM обычно отрицательное: на нём срок и уезжал за окно.
    for window_ms <- [1_000, 7_000, 60_000] do
      key = {:rate_limit_test, make_ref()}

      assert :ok = RateLimit.hit(key, 2, window_ms)
      assert :ok = RateLimit.hit(key, 2, window_ms)
      assert {:error, retry_after_ms} = RateLimit.hit(key, 2, window_ms)

      assert retry_after_ms in 1..window_ms,
             "окно #{window_ms} мс, ждать #{retry_after_ms} мс"
    end
  end
end
