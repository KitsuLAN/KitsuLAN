defmodule Kitsulan.Guilds.MediaFilter do
  @moduledoc """
  Правила 2.3.2 для новых медиа сообщества. Ветка использует родительский канал.
  Наличие роли проверяем по Member.role_ids без @everyone. Для интеграции без
  участника нельзя предполагать наличие роли. Настройка каталога не меняет
  выбранный владельцем режим после снятия с публикации.
  """
  alias Kitsulan.Guilds.Mature

  @type mode :: :disabled | :without_roles | :everyone
  @type outcome :: :clear | :sensitive | :unverified

  @spec mode(map(), map(), boolean()) :: mode()
  def mode(guild, channel, published?) do
    cond do
      Mature.adult?(guild, channel) -> :disabled
      published? -> :everyone
      guild.explicit_content_filter == 0 -> :disabled
      guild.explicit_content_filter == 1 -> :without_roles
      true -> :everyone
    end
  end

  @spec required?(mode(), map() | nil) :: boolean()
  def required?(:disabled, _), do: false
  def required?(:without_roles, %{role_ids: [_ | _]}), do: false
  def required?(_, _), do: true

  @doc """
  Только результат запрошенной проверки. Неполный ответ, отказ и таймаут
  требуют предупреждения. Этот результат не снимает отметки автора и источника.
  """
  @spec outcome(term()) :: outcome()
  def outcome({:ok, :clear}), do: :clear
  def outcome({:ok, :sensitive}), do: :sensitive
  def outcome(_), do: :unverified
end
