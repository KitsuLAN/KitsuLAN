defmodule Kitsulan.Repo.Migrations.CreateReactionsAndPins do
  use Ecto.Migration

  # Ш4в: реакции и закрепы (Р59, Р75). Пишет только писатель канала —
  # процесс гильдии или личного канала, — поэтому сводка в строке сообщения
  # и пределы не расходятся с реакциями.
  def change do
    alter table(:messages) do
      # Сводка реакций по эмодзи в порядке появления: новый эмодзи — в конец,
      # эмодзи без реакций уходит. Два массива одной длины.
      add :reaction_emojis, {:array, :text}, null: false, default: []
      add :reaction_counts, {:array, :integer}, null: false, default: []
      # NULL — не закреплено.
      add :pinned_at, :utc_datetime_usec
    end

    # Закреплённые канала — для списка и предела 50.
    create index(:messages, [:channel_id, :pinned_at],
             where: "pinned_at IS NOT NULL",
             name: :messages_pinned
           )

    # Кто чем отреагировал: «поставил ли сам» и повтор без двойного счёта.
    create table(:message_reactions, primary_key: false) do
      add :message_id, references(:messages, type: :bigint, on_delete: :delete_all),
        primary_key: true

      add :user_id, references(:users, type: :bigint, on_delete: :delete_all), primary_key: true
      add :emoji, :text, primary_key: true
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end
  end
end
