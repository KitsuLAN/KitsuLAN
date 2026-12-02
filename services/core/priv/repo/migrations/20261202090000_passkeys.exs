defmodule Kitsulan.Repo.Migrations.Passkeys do
  use Ecto.Migration

  # Passkey (WebAuthn, Ш5.5, Р29): способ входа вида 2. Id ключа у браузера — уникален в инстансе;
  # открытый ключ — COSE в CBOR, байтами от ключа; счётчик подписей — чтобы заметить копию ключа.
  def change do
    alter table(:credentials) do
      add :passkey_id, :binary
      add :public_key, :binary
      add :sign_count, :bigint, null: false, default: 0
    end

    create unique_index(:credentials, [:passkey_id], where: "kind = 2")

    create constraint(:credentials, :passkey_key,
             check: "kind <> 2 OR (passkey_id IS NOT NULL AND public_key IS NOT NULL)"
           )

    # Вызовы ключа: годятся один раз и 5 минут; хранится хеш. Регистрация и подтверждение — для
    # человека, вход — ничей. Просроченные убирает уборка.
    create table(:passkey_challenges, primary_key: false) do
      add :challenge_hash, :binary, primary_key: true
      add :purpose, :smallint, null: false
      add :user_id, references(:users, type: :bigint, on_delete: :delete_all)
      add :expires_at, :timestamptz, null: false
    end

    create constraint(:passkey_challenges, :purpose, check: "purpose BETWEEN 1 AND 3")
    create index(:passkey_challenges, [:expires_at])
  end
end
