defmodule Kitsulan.Identity.Username do
  @moduledoc """
  Правила имени пользователя (Р11, Р30, Р81, Р370): `a–z`, `0–9`, `_`, `.`, от 2 до
  32 символов, без учёта регистра — хранится в нижнем регистре. Только
  латиница: похожими буквами другого алфавита чужое имя не подменить. `.` и
  `_` — только между буквами и цифрами: не в начале, не в конце и не два
  подряд (`a._b` — тоже), поэтому имени из одних разделителей не бывает.
  Отображаемое имя — на любом языке, это отдельное поле.

  То же правило — в CHECK `username_form` таблицы `users` и в клиенте
  (`clients/desktop/src/kitsulan/identity/UsernameRule.ts`); общие случаи для
  проверки — `test/fixtures/username_cases.json`.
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

      not Regex.match?(~r/\A[a-z0-9]+(?:[._][a-z0-9]+)*\z/, username) ->
        {:error, "Имя пользователя: «.» и «_» — только между буквами и цифрами", :bad_format, %{}}

      username in @reserved ->
        {:error, "Имя пользователя: занято системой", :taken, %{}}

      true ->
        :ok
    end
  end
end
