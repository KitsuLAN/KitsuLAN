defmodule Kitsulan.Repo.Migrations.HeldFiles do
  use Ecto.Migration

  # Большие файлы на узле (Ш6г, Р227–Р231) — в строке вложения (Р311): до какого срока узел обязан
  # держать копию (NULL — файл не большой или закреплён при отправке), закреп и «вне квоты» по правилу
  # размещения (Ш6е, Р241). Закреплённые и вне квоты в квоты не идут; по остальным ядро считает квоты
  # человека и сообщества — индексы только по ним. И закреп в очереди снятия ссылок: его снимают до
  # ссылки.
  def change do
    alter table(:message_attachments) do
      add :held_until, :timestamptz
      add :pinned, :boolean, null: false, default: false
      add :outside_quota, :boolean, null: false, default: false
    end

    for owner <- [:author_id, :guild_id] do
      create index(:message_attachments, [owner, :held_until],
               name: "message_attachments_quota_#{owner}",
               where: "held_until IS NOT NULL AND NOT pinned AND NOT outside_quota"
             )
    end

    alter table(:file_releases) do
      add :pinned, :boolean, null: false, default: false
    end
  end
end
