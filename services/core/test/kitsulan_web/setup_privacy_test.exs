defmodule KitsulanWeb.SetupPrivacyTest do
  use KitsulanWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog

  alias Kitsulan.Instance.{Boot, SetupCode}

  setup do
    original = Application.fetch_env!(:kitsulan, :privacy)
    SetupCode.clear_here()

    on_exit(fn ->
      Application.put_env(:kitsulan, :privacy, original)
      SetupCode.clear_here()
    end)
  end

  test "обычный и отладочный запуск печатают код, CLI заменяет его на том же узле" do
    for profile <- ["standard", "development"] do
      Application.put_env(:kitsulan, :privacy, profile)
      log = capture_log(fn -> :ignore = Boot.init([]) end)
      [_, code] = Regex.run(~r/Код первоначальной настройки: (\S+)/, log)
      assert SetupCode.valid?(code)
      replacement = capture_io(fn -> Kitsulan.AdminCLI.main(["setup-code"]) end)
      refute SetupCode.valid?(code)
      assert SetupCode.valid?(String.trim(replacement))
    end
  end

  test "строгий запуск не выпускает код, срок кода CLI ограничен десятью минутами" do
    Application.put_env(:kitsulan, :privacy, "strict")
    log = capture_log(fn -> :ignore = Boot.init([]) end)
    refute log =~ "Код первоначальной настройки:"
    key = {SetupCode, :hash}
    assert :persistent_term.get(key, nil) == nil
    before_issue = System.monotonic_time(:second)
    code = capture_io(fn -> Kitsulan.AdminCLI.main(["setup-code"]) end) |> String.trim()
    {hash, deadline} = :persistent_term.get(key)
    assert deadline in (before_issue + 600)..(System.monotonic_time(:second) + 600)
    assert SetupCode.valid?(code)
    :persistent_term.put(key, {hash, System.monotonic_time(:second)})
    refute SetupCode.valid?(code)
  end
end
