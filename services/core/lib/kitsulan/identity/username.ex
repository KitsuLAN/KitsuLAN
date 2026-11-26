defmodule Kitsulan.Identity.Username do
  @moduledoc """
  Правила имени пользователя (Р11, Р30, Р81): `a–z`, `0–9`, `_`, `.`, от 2 до
  32 символов, без учёта регистра — хранится в нижнем регистре. Только
  латиница: похожими буквами другого алфавита чужое имя не подменить. Точка
  не в начале, не в конце и не две подряд. Отображаемое имя — на любом
  языке, это отдельное поле.
  """

  # Совпадают с упоминаниями и служебными именами.
  @reserved ~w(everyone here system kitsulan)

  @spec normalize(String.t()) :: String.t()
  def normalize(username), do: username |> String.trim() |> String.downcase()

  @doc "Проверяет уже нормализованное имя пользователя."
  @spec validate(String.t()) :: :ok | {:error, String.t()}
  def validate(username) do
    cond do
      byte_size(username) < 2 or byte_size(username) > 32 ->
        {:error, "Имя пользователя: от 2 до 32 символов"}

      not Regex.match?(~r/\A[a-z0-9._]+\z/, username) ->
        {:error, "Имя пользователя: только a–z, 0–9, «_» и «.»"}

      String.starts_with?(username, ".") or String.ends_with?(username, ".") or
          String.contains?(username, "..") ->
        {:error, "Имя пользователя: точка не в начале, не в конце и не две подряд"}

      username in @reserved ->
        {:error, "Имя пользователя: занято системой"}

      true ->
        :ok
    end
  end
end
