defmodule Kitsulan.Messages.SearchRollbackTest do
  use Kitsulan.DataCase, async: false

  for field <- ["search_ru", "search_en"] do
    @field field
    test "подготовленный поиск по #{field} переживает откат первой транзакции" do
      # PREPARE живёт в соединении дольше транзакции. Первое обращение к псевдониму
      # не должно оставлять в запросе ссылку на отменённую запись pg_search.
      name = "probe_#{@field}_#{System.unique_integer([:positive])}"
      sql = "EXECUTE #{name}('rollbackprobe')"

      {:error, before} =
        Repo.transaction(fn ->
          Repo.query!("""
          PREPARE #{name}(text) AS
          SELECT id FROM messages
          WHERE messages_search_text(content, release, forward)::pdb.alias('#{@field}') &&& $1
          LIMIT 1
          """)

          Repo.rollback(Repo.query!(sql).rows)
        end)

      assert Repo.query!(sql).rows == before
      Repo.query!("DEALLOCATE #{name}")
    end
  end
end
