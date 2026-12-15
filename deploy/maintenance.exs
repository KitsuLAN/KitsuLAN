# Исполняется через release RPC на предыдущей версии ядра, включая А2.
# Временно заменяем только объявление. Остальные поля страницы и правки
# администратора, сделанные во время предупреждения, сохраняются.
import Ecto.Query
alias Kitsulan.{Home, Repo, Snowflake}
alias Kitsulan.Page.V1.{Notice, Page}

{:ok, result} =
  Repo.transaction(fn ->
    Repo.insert!(%Home.Row{id: 1, version: 0, page: Page.encode(%Page{})}, on_conflict: :nothing)
    row = Repo.one!(from r in Home.Row, where: r.id == 1, lock: "FOR UPDATE")
    page = Page.decode(row.page)

    case operation do
      :prepare ->
        original = if page.notice, do: Base.encode64(Notice.encode(page.notice)), else: ""
        {:prepared, row.version, Snowflake.next_id(), original}

      {:warn, version, id, deadline} when row.version == version ->
        time = DateTime.from_unix!(deadline) |> Calendar.strftime("%H:%M:%S UTC")

        notice = %Notice{
          id: id,
          text: "В #{time} начнётся обслуживание KitsuLAN. Сохраните работу. Звонки и трансляции прервутся.",
          ends_at_ms: deadline * 1000
        }

        {:save, row, %{page | notice: notice}}

      {:restore, id, original} when page.notice.id == id ->
        notice = if original != "", do: Notice.decode(Base.decode64!(original))
        {:save, row, %{page | notice: notice}}

      {:restore, _, _} ->
        :unchanged

      _ ->
        Repo.rollback(:page_changed)
    end
    |> case do
      {:save, row, updated} ->
        version = row.version + 1
        Repo.update!(Ecto.Changeset.change(row, version: version, page: Page.encode(updated)))
        {:publish, version, updated}

      other ->
        other
    end
  end)

case result do
  {:publish, version, page} ->
    Phoenix.PubSub.broadcast(Kitsulan.PubSub, Home.topic(), {:instance_home, version, page})
    IO.puts("OK")

  {:prepared, version, id, original} ->
    IO.puts("#{version}:#{id}:#{original}")

  :unchanged ->
    IO.puts("OK")
end
