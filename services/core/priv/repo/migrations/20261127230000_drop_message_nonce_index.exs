defmodule Kitsulan.Repo.Migrations.DropMessageNonceIndex do
  use Ecto.Migration

  # Повтор отправки ловит таблица мутаций (Р89) или Idempotency-Key у HTTP;
  # `nonce` сообщения — только эхо автору. Уникальный индекс на самой большой
  # таблице больше не нужен (Ш5.3г).
  def change do
    drop unique_index(:messages, [:author_id, :nonce],
           where: "nonce <> 0",
           name: :messages_author_nonce
         )
  end
end
