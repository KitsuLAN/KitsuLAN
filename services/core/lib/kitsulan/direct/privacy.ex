defmodule Kitsulan.Direct.Privacy do
  @moduledoc "Правила получателя для начала звонка и добавления в групповые ЛС."
  alias Kitsulan.{Direct, Relationships, Settings}
  alias Kitsulan.Relationships.Friends

  @friends_of_friends 1
  @guilds 2
  @everyone 4
  @friends 8
  @nobody 16

  def can_call?(id, id), do: false

  def can_call?(actor, target) do
    is_nil(Direct.bot_access(actor, target)) and call_allowed?(actor, target)
  end

  defp call_allowed?(actor, target) do
    # Бит 32 управляет только звуком на устройствах получателя.
    case Bitwise.band(flags(target, :incoming_call_flags, @guilds), 31) do
      @nobody ->
        false

      @guilds ->
        Direct.deliverable?(actor, target)

      audience ->
        not Relationships.blocked_between?(actor, target) and
          allowed?(actor, target, audience)
    end
  end

  def can_add_to_group?(id, id), do: false

  def can_add_to_group?(actor, target) do
    is_nil(Direct.bot_access(actor, target)) and Direct.deliverable?(actor, target) and
      allowed?(actor, target, flags(target, :group_dm_add_permission_flags, @friends))
  end

  defp allowed?(_, _, @nobody), do: false
  defp allowed?(_, _, @everyone), do: true

  defp allowed?(actor, target, audience) do
    Friends.friends?(actor, target) or
      (Bitwise.band(audience, @guilds) != 0 and Direct.deliverable?(actor, target)) or
      (Bitwise.band(audience, @friends_of_friends) != 0 and Friends.mutual(actor, target) != [])
  end

  defp flags(target, field, default) do
    {value, _} = Map.get(Settings.user_settings(target).fields, field, {default, 0})
    value
  end
end
