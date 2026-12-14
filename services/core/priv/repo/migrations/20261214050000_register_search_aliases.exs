defmodule Kitsulan.Repo.Migrations.RegisterSearchAliases do
  use Ecto.Migration

  # Типы pdb.simple в индексе не регистрируют сами pdb.alias в запросах.
  # pg_search 0.26.8 создаёт запись при разборе SQL. Если первый запрос
  # откатился, PREPARE остаётся в соединении со ссылкой на исчезнувший id.
  # Регистрируем оба типа в транзакции миграции, до работы пула приложения.
  def up do
    execute "SELECT NULL::pdb.alias('search_ru') IS NULL, NULL::pdb.alias('search_en') IS NULL"
  end

  # Кэшем управляет расширение. Его записи нужны и предыдущей версии поиска.
  def down, do: :ok
end
