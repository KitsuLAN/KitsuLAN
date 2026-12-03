defmodule Kitsulan.Identity.ShortCode do
  @moduledoc """
  Короткий код для человека: вход с другого устройства (`Kitsulan.Identity.Handoff`) и ответ ключа
  через ядро (`Kitsulan.Identity.PasskeyRelays`) — 12 знаков без похожих, ~59 бит, в базе только хеш;
  адрес короткой ссылки (`Kitsulan.ShortLinks`, Р340) — 8 знаков, ~40 бит.
  """

  alias Kitsulan.Secret

  # Как у клиента Fluxer (`DesktopHandoffCode`): без похожих знаков.
  @alphabet "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
  @length 12

  @doc "Новый код: равномерно по алфавиту (байты от 248 = 8 × 31 отбрасываются)."
  @spec new(pos_integer()) :: String.t()
  def new(length \\ @length), do: new(length, [])

  defp new(length, acc) when length(acc) == length, do: Enum.join(acc)

  defp new(length, acc) do
    <<byte>> = :crypto.strong_rand_bytes(1)

    if byte < 248,
      do: new(length, [String.at(@alphabet, rem(byte, 31)) | acc]),
      else: new(length, acc)
  end

  @doc """
  Код с разделителями и в любом регистре → канонический вид (заглавные, без разделителей); чужие
  знаки или не та длина — `:error`.
  """
  @spec canonical(String.t(), pos_integer()) :: {:ok, String.t()} | :error
  def canonical(code, length \\ @length) when is_binary(code) do
    normalized = code |> String.upcase() |> String.replace(~r/[^A-Z0-9]/u, "")

    if String.length(normalized) == length and
         String.graphemes(normalized) |> Enum.all?(&String.contains?(@alphabet, &1)),
       do: {:ok, normalized},
       else: :error
  end

  @doc "Код с разделителями и в любом регистре → хеш канонического вида; чужие знаки — `:error`."
  @spec hash(String.t()) :: {:ok, binary()} | :error
  def hash(code) when is_binary(code) do
    with {:ok, normalized} <- canonical(code), do: {:ok, Secret.hash(normalized)}
  end
end
