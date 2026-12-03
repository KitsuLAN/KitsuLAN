defmodule Kitsulan.Repo.Migrations.ClusterNodes do
  use Ecto.Migration

  # Номера узлов Snowflake в кластере ядра (Р342): узел берёт номер в аренду и продлевает её; отметка
  # «выдано до» (Р295) — в той же строке, а не в файле узла: номер переходит к другой машине вместе с
  # отметкой, и новый хозяин номера продолжает после неё. Без кластера строк нет — номер и отметка, как
  # раньше, из окружения и файла. 1023 — запасной генератор базы (Р313), узлу его не выдать. Права рабочей
  # роли (Р314) — по умолчанию.
  def change do
    create table(:cluster_nodes, primary_key: false) do
      add :node_id, :integer, primary_key: true

      # Имя узла Erlang (`kitsulan@адрес`): тот же узел после перезапуска забирает свой номер сразу.
      add :owner, :text, null: false
      add :expires_at, :timestamptz, null: false
      # Время Unix, мс: id со временем позже не выдавались.
      add :reserved_until, :bigint, null: false, default: 0
    end

    create constraint(:cluster_nodes, :node_id_range, check: "node_id >= 0 AND node_id < 1023")
  end
end
