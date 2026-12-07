defmodule Kitsulan.Instance.KeyTest do
  # `load!/1` меняет ключ инстанса для всех — после асинхронных тестов, и ключ возвращается.
  use ExUnit.Case, async: false

  alias Kitsulan.Instance.{Key, Native}

  @vector "test/fixtures/rfc10073_mldsa44_ed25519.json" |> File.read!() |> JSON.decode!()

  defp b64(field), do: Base.decode64!(@vector[field])

  describe "составная подпись MLDSA44-Ed25519-SHA512 (RFC 10073, Р366)" do
    test "вектор RFC: из закрытого ключа — тот же открытый, подписи проходят" do
      <<seed::binary-size(32), ed_secret::binary-size(32)>> = b64("sk")
      {:ok, {mldsa_public, _}} = Native.mldsa44_keypair(seed)
      {ed_public, _} = :crypto.generate_key(:eddsa, :ed25519, ed_secret)
      public = b64("pk")
      assert mldsa_public <> ed_public == public

      message = b64("m")
      context = b64("ctx")
      assert Key.composite_verify(public, message, b64("s"))
      assert Key.composite_verify(public, message, b64("sWithContext"), context)

      refute Key.composite_verify(public, message, b64("s"), context)
      refute Key.composite_verify(public, message, b64("sWithContext"))
      refute Key.composite_verify(public, message <> "!", b64("s"))
    end

    test "вектор RFC: подменённая любая половина подписи — не проходит" do
      public = b64("pk")
      message = b64("m")
      <<mldsa::binary-size(2420), ed::binary-size(64)>> = b64("s")

      refute Key.composite_verify(public, message, flip(mldsa) <> ed)
      refute Key.composite_verify(public, message, mldsa <> flip(ed))
      refute Key.composite_verify(public, message, mldsa)
      refute Key.composite_verify(binary_part(public, 0, 1312), message, b64("s"))
    end

    test "подпись инстанса: 2484 байта, проверяется его составным ключом" do
      public = Key.composite_public_key()
      assert byte_size(public) == 1344
      assert binary_part(public, 1312, 32) == Key.public_key()

      signature = Key.composite_sign("удостоверение")
      assert byte_size(signature) == 2484
      assert Key.composite_verify(public, "удостоверение", signature)
      refute Key.composite_verify(public, "другое", signature)

      with_context = Key.composite_sign(["удостоверение"], "федерация")
      assert Key.composite_verify(public, "удостоверение", with_context, "федерация")
      refute Key.composite_verify(public, "удостоверение", with_context)
    end

    test "связка: Ed25519 инстанса подписал его ключ ML-DSA-44" do
      mldsa_public = Key.mldsa44_public_key()
      assert byte_size(mldsa_public) == 1312
      message = Key.binding_message(Key.public_key(), mldsa_public)

      assert :crypto.verify(:eddsa, :none, message, Key.binding(), [Key.public_key(), :ed25519])

      refute :crypto.verify(:eddsa, :none, message <> "x", Key.binding(), [
               Key.public_key(),
               :ed25519
             ])
    end
  end

  describe "файлы ключа" do
    setup do
      dir = Path.join(System.tmp_dir!(), "kitsulan-key-#{System.unique_integer([:positive])}")
      original = Application.fetch_env!(:kitsulan, :data_dir)

      on_exit(fn ->
        Key.load!(original)
        File.rm_rf!(dir)
      end)

      %{dir: dir}
    end

    test "ML-DSA-44 — 32 байта зерна, 0600; при новом старте ключи те же", %{dir: dir} do
      :ok = Key.load!(dir)
      path = Path.join(dir, "instance_mldsa44")
      assert byte_size(File.read!(path)) == 32
      assert File.stat!(path).mode |> Bitwise.band(0o777) == 0o600

      public = Key.composite_public_key()
      signature = Key.composite_sign("до перезапуска")

      :ok = Key.load!(dir)
      assert Key.composite_public_key() == public
      assert Key.composite_verify(public, "до перезапуска", signature)
    end

    test "у инстанса до Р366 (только Ed25519) — ключ ML-DSA появляется, Ed25519 прежний",
         %{dir: dir} do
      File.mkdir_p!(dir)
      ed_secret = :crypto.strong_rand_bytes(32)
      File.write!(Path.join(dir, "instance_ed25519"), ed_secret)
      {ed_public, _} = :crypto.generate_key(:eddsa, :ed25519, ed_secret)

      :ok = Key.load!(dir)
      assert Key.public_key() == ed_public
      assert File.exists?(Path.join(dir, "instance_mldsa44"))
    end

    test "файл ML-DSA не того размера — старт не идёт", %{dir: dir} do
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "instance_mldsa44"), "короткий")
      assert_raise RuntimeError, ~r/ожидалось 32 байта ключа ML-DSA-44/, fn -> Key.load!(dir) end
    end
  end

  defp flip(<<first, rest::binary>>), do: <<Bitwise.bxor(first, 1), rest::binary>>
end
