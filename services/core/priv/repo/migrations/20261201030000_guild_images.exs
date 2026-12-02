defmodule Kitsulan.Repo.Migrations.GuildImages do
  use Ecto.Migration

  # Баннер, заставка приглашения и фон карточки приглашения в чате (Р289) — рядом со значком; размеры
  # — из Kitsunebi.
  def change do
    alter table(:guilds) do
      add :banner_blake3, :blake3
      add :banner_width, :integer
      add :banner_height, :integer
      add :detached_banner, :boolean, null: false, default: false
      add :splash_blake3, :blake3
      add :splash_width, :integer
      add :splash_height, :integer
      add :splash_card_alignment, :smallint, null: false, default: 1
      add :embed_splash_blake3, :blake3
      add :embed_splash_width, :integer
      add :embed_splash_height, :integer
    end

    create constraint(:guilds, :splash_card_alignment,
             check: "splash_card_alignment IN (1, 2, 3)"
           )
  end
end
