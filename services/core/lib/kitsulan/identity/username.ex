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

  @doc """
  Проверяет уже нормализованное имя пользователя: `:ok` или `{:error, текст, причина, значения}` —
  причина поля для `Kitsulan.Error.violation/3`.
  """
  @spec validate(String.t()) :: :ok | {:error, String.t(), atom(), map()}
  def validate(username) do
    cond do
      byte_size(username) < 2 ->
        {:error, "Имя пользователя: от 2 до 32 символов", :too_short, %{min: 2, unit: :chars}}

      byte_size(username) > 32 ->
        {:error, "Имя пользователя: от 2 до 32 символов", :too_long, %{max: 32, unit: :chars}}

      not Regex.match?(~r/\A[a-z0-9._]+\z/, username) ->
        {:error, "Имя пользователя: только a–z, 0–9, «_» и «.»", :bad_format, %{}}

      String.starts_with?(username, ".") or String.ends_with?(username, ".") or
          String.contains?(username, "..") ->
        {:error, "Имя пользователя: точка не в начале, не в конце и не две подряд", :bad_format,
         %{}}

      username in @reserved ->
        {:error, "Имя пользователя: занято системой", :taken, %{}}

      true ->
        :ok
    end
  end
end
