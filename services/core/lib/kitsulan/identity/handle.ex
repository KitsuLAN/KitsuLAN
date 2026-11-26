defmodule Kitsulan.Identity.Handle do
  @moduledoc """
  Правила handle (Р11, Р30): `a–z`, `0–9`, `_`, `.`, от 2 до 32 символов, без
  учёта регистра — хранится в нижнем регистре. Только латиница: похожими
  буквами другого алфавита чужой handle не подменить. Точка не в начале, не
  в конце и не две подряд. Отображаемое имя — на любом языке, это отдельное
  поле.
  """

  # Совпадают с упоминаниями и служебными именами.
  @reserved ~w(everyone here system kitsulan)

  @spec normalize(String.t()) :: String.t()
  def normalize(handle), do: handle |> String.trim() |> String.downcase()

  @doc "Проверяет уже нормализованный handle."
  @spec validate(String.t()) :: :ok | {:error, String.t()}
  def validate(handle) do
    cond do
      byte_size(handle) < 2 or byte_size(handle) > 32 ->
        {:error, "handle: от 2 до 32 символов"}

      not Regex.match?(~r/\A[a-z0-9._]+\z/, handle) ->
        {:error, "handle: только a–z, 0–9, «_» и «.»"}

      String.starts_with?(handle, ".") or String.ends_with?(handle, ".") or
          String.contains?(handle, "..") ->
        {:error, "handle: точка не в начале, не в конце и не две подряд"}

      handle in @reserved ->
        {:error, "handle: занят системой"}

      true ->
        :ok
    end
  end
end
