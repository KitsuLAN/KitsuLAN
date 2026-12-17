defmodule Kitsulan.Guilds.MemberProfile do
  @moduledoc "Профиль действует только в пределах текущего участия в сообществе (Р392)."
  import Ecto.Query
  alias Kitsulan.{Error, Identity, Repo}
  alias Kitsulan.Files.ImageFields
  alias Kitsulan.Guilds.Member

  @images [avatar_blake3: nil, banner_blake3: nil]

  # Оба участия проверяются одним запросом, включая удаление сообщества.
  def fetch(0, _, _), do: nil

  def fetch(guild_id, viewer, user_id) do
    Repo.one(
      from m in Member.of_user(user_id),
        join: v in Member,
        on: v.guild_id == m.guild_id and v.user_id == ^viewer,
        where: m.guild_id == ^guild_id,
        select: %{
          bio: m.bio,
          pronouns: m.pronouns,
          accent_color: m.accent_color,
          banner_blake3: m.banner_blake3
        }
    )
  end

  def ref(patch), do: ImageFields.ref(@images, patch)

  def changes(member, patch) do
    flags = patch[:profile_flags] || member.profile_flags

    with :ok <- validate_flags(flags, patch),
         {:ok, text} <- Identity.about_changes(patch),
         {:ok, color} <- Identity.ProfileDetails.changes(Map.take(patch, [:accent_color])) do
      attrs = patch |> unset(flags, :avatar_blake3, 1) |> unset(flags, :banner_blake3, 2)
      fields = for {key, value} <- text, do: {key, if(value != "", do: value)}

      {:ok,
       [profile_flags: flags] ++
         fields ++ Map.to_list(color) ++ ImageFields.changes(@images, attrs)}
    end
  end

  defp validate_flags(flags, patch) do
    if flags in 0..3 and
         (Bitwise.band(flags, 1) == 0 or patch[:avatar_blake3] in [nil, ""]) and
         (Bitwise.band(flags, 2) == 0 or patch[:banner_blake3] in [nil, ""]) do
      :ok
    else
      {:error, Error.invalid("profile_flags", "неверный режим наследования картинок")}
    end
  end

  defp unset(attrs, flags, key, bit) do
    if Bitwise.band(flags, bit) == 0, do: attrs, else: Map.put(attrs, key, "")
  end

  def replaced(member, changes) do
    for {field, _} <- @images,
        Keyword.has_key?(changes, field),
        old = Map.get(member, field),
        old != nil,
        do: old
  end
end
