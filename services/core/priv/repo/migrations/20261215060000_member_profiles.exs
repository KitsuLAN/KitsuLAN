defmodule Kitsulan.Repo.Migrations.MemberProfiles do
  use Ecto.Migration

  @bit Bitwise.bsl(1, 36)

  def up do
    alter table(:members) do
      add :avatar_blake3, :blake3
      add :banner_blake3, :blake3
      add :profile_flags, :integer, null: false, default: 0
      add :bio, :text
      add :pronouns, :text
      add :accent_color, :integer
    end

    create constraint(:members, :member_profile_fields,
             check: """
               profile_flags BETWEEN 0 AND 3 AND accent_color BETWEEN 0 AND 16777215
               AND (avatar_blake3 IS NULL OR (octet_length(avatar_blake3) = 32 AND profile_flags & 1 = 0))
               AND (banner_blake3 IS NULL OR (octet_length(banner_blake3) = 32 AND profile_flags & 2 = 0))
             """
           )

    # В том числе каскад при уборке сообщества и временное участие.
    execute """
    CREATE FUNCTION release_member_profile() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      INSERT INTO file_releases(namespace, blake3, pinned, inserted_at)
      SELECT 'kitsulan:instance', hash, false, now()
      FROM unnest(ARRAY[OLD.avatar_blake3, OLD.banner_blake3]) AS hash WHERE hash IS NOT NULL;
      RETURN OLD;
    END
    $$
    """

    execute """
    CREATE TRIGGER release_member_profile AFTER DELETE ON members
      FOR EACH ROW WHEN (OLD.avatar_blake3 IS NOT NULL OR OLD.banner_blake3 IS NOT NULL)
      EXECUTE FUNCTION release_member_profile()
    """

    execute "UPDATE roles SET permissions = permissions | #{@bit} WHERE id = guild_id"
  end

  def down do
    execute "DROP TRIGGER release_member_profile ON members"
    execute "DROP FUNCTION release_member_profile()"
    drop constraint(:members, :member_profile_fields)

    alter table(:members) do
      remove :avatar_blake3
      remove :banner_blake3
      remove :profile_flags
      remove :bio
      remove :pronouns
      remove :accent_color
    end

    execute "UPDATE roles SET permissions = permissions & ~#{@bit} WHERE permissions & #{@bit} <> 0"
  end
end
