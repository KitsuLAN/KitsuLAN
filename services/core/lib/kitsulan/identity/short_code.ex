defmodule Kitsulan.Identity.ShortCode do
  @moduledoc """
  Короткий код для человека: вход с другого устройства (`Kitsulan.Identity.Handoff`) и ответ ключа
  через ядро (`Kitsulan.Identity.PasskeyRelays`). 12 знаков без похожих — ~59 бит; в базе — только хеш.
  """

  alias Kitsulan.Secret

  # Как у клиента Fluxer (`DesktopHandoffCode`): без похожих знаков.
  @alphabet "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
  @length 12

  @doc "Новый код: равномерно по алфавиту (байты от 248 = 8 × 31 отбрасываются)."
  @spec new() :: String.t()
  def new, do: new([])

  defp new(acc) when length(acc) == @length, do: Enum.join(acc)

  defp new(acc) do
    <<byte>> = :crypto.strong_rand_bytes(1)

    if byte < 248,
      do: new([String.at(@alphabet, rem(byte, 31)) | acc]),
      else: new(acc)
  end

  @doc "Код с разделителями и в любом регистре → хеш канонического вида; чужие знаки — `:error`."
  @spec hash(String.t()) :: {:ok, binary()} | :error
  def hash(code) when is_binary(code) do
    normalized = code |> String.upcase() |> String.replace(~r/[^A-Z0-9]/u, "")

    if String.length(normalized) == @length and
         String.graphemes(normalized) |> Enum.all?(&String.contains?(@alphabet, &1)),
       do: {:ok, Secret.hash(normalized)},
       else: :error
  end
end
