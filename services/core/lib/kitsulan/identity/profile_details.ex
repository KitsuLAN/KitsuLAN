defmodule Kitsulan.Identity.ProfileDetails do
  @moduledoc "Цвет профиля, местное время и видимость значков (Р390–Р391)."

  alias Kitsulan.{Direct, Error, Relationships, Repo}

  def validate_mentions(value) when value in [nil, 0, 1, 2, 5, 6], do: :ok

  def validate_mentions(_),
    do: {:error, Error.invalid("mention_flags", "неверное предпочтение упоминания")}

  def changes(attrs) do
    with :ok <- validate_mentions(attrs[:mention_flags]), do: details(attrs)
  end

  defp details(attrs) do
    color = attrs[:accent_color]
    flags = attrs[:timezone_privacy_flags]
    zone = attrs[:timezone]
    hidden = attrs[:hidden_instance_badges]

    cond do
      hidden != nil and
          (length(hidden) > 1000 or Enum.any?(hidden, &(&1 not in 1..9_223_372_036_854_775_807))) ->
        {:error, Error.invalid("hidden_instance_badges", "неверный список значков")}

      color != nil and color not in -1..0xFFFFFF ->
        {:error, Error.invalid("accent_color", "нужен цвет RGB")}

      flags != nil and flags not in 0..7 ->
        {:error, Error.invalid("timezone_privacy_flags", "неизвестные правила видимости")}

      zone not in [nil, ""] and not valid_zone?(zone) ->
        {:error, Error.invalid("timezone", "неизвестный часовой пояс")}

      true ->
        changes =
          %{
            accent_color: color,
            mention_flags: attrs[:mention_flags],
            timezone: zone,
            timezone_privacy_flags: flags,
            hidden_instance_badges: hidden && Enum.sort(Enum.uniq(hidden)),
            hide_admin_badge: attrs[:hide_admin_badge]
          }
          |> Map.reject(fn {_, value} -> is_nil(value) end)
          |> Map.new(fn
            {:accent_color, -1} -> {:accent_color, nil}
            {:timezone, ""} -> {:timezone, nil}
            pair -> pair
          end)

        {:ok, changes}
    end
  end

  # Не принимать произвольные POSIX-правила и неоднозначные сокращения зон.
  defp valid_zone?(name) do
    byte_size(name) <= 128 and
      (name == "UTC" or Regex.match?(~r/^[A-Za-z_]+(?:\/[A-Za-z0-9_+-]+)+$/, name)) and
      not is_nil(offset_at(name, DateTime.utc_now()))
  end

  # Вызывается после проверки доступа к самому профилю. Название зоны не покидает ядро.
  def offset(%{timezone: nil}, _viewer), do: nil
  def offset(%{timezone_privacy_flags: 0}, _viewer), do: nil

  def offset(user, viewer) do
    if viewer == user.id or
         (allowed?(user, viewer) and not Relationships.blocked_between?(viewer, user.id)) do
      offset_at(user.timezone, DateTime.utc_now())
    end
  end

  defp allowed?(%{id: id, timezone_privacy_flags: flags}, viewer) do
    Bitwise.band(flags, 1) != 0 or
      (Bitwise.band(flags, 2) != 0 and Relationships.Friends.friends?(id, viewer)) or
      (Bitwise.band(flags, 4) != 0 and Direct.shared_guild?(id, viewer))
  end

  def offset_at(zone, instant) do
    # Проверяем конкретную зону, без перечисления всех файлов tzdata на сервере.
    sql = """
    SELECT (extract(epoch FROM
      (timezone($1::text, $2::timestamptz) - timezone('UTC', $2::timestamptz))) / 60)::int
    """

    # Вне транзакции Postgrex не может создать SAVEPOINT. Внутри него ошибка
    # неизвестной зоны не должна прерывать всю транзакцию.
    opts = if Repo.in_transaction?(), do: [mode: :savepoint], else: []

    case Repo.query(sql, [zone, instant], opts) do
      {:ok, %{rows: [[minutes]]}} -> minutes
      {:error, %Postgrex.Error{postgres: %{code: :invalid_parameter_value}}} -> nil
      {:error, error} -> raise error
    end
  end
end
