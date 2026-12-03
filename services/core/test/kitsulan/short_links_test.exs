defmodule Kitsulan.ShortLinksTest do
  @moduledoc "Р340: короткие ссылки `/s/<код>` — цель, та же ссылка, предел, срок, удаление, журнал."
  # Меняет настройку инстанса (чужие ссылки) — не параллельно.
  use Kitsulan.DataCase, async: false

  import Ecto.Query

  alias Kitsulan.{Audit, Error, Repo, ShortLinks}
  alias Kitsulan.Instance.Settings
  alias Kitsulan.ShortLinks.ShortLink

  setup do
    # Строка настроек — при первом обращении; чужие ссылки по умолчанию выключены.
    Kitsulan.Instance.settings()
    on_exit(fn -> Kitsulan.Instance.settings_changed() end)
    :ok
  end

  describe "проверка цели" do
    test "свой путь — от «/», с запросом и якорем" do
      assert {:ok, false, "/channels/1/2/3"} = ShortLinks.check_target({:path, "/channels/1/2/3"})

      assert {:ok, false, "/invite/ABCDE-FGHJK?x=1#y"} =
               ShortLinks.check_target({:path, "/invite/ABCDE-FGHJK?x=1#y"})
    end

    test "свой путь — не на чужой сайт и не петлёй" do
      for path <- [
            "//evil.example/x",
            "https://evil.example/",
            "channels/1",
            "/\\evil.example",
            "/a b",
            "/a\tb",
            "/s/ABCDEFGH",
            "/S/abcdefgh",
            "/d/ABCDEFGHJKMN",
            "/s",
            ""
          ] do
        assert {:error, %Error{code: :invalid_argument} = error} =
                 ShortLinks.check_target({:path, path}),
               "#{inspect(path)} прошёл"

        assert [%{field: "path"}] = error.field_violations
      end
    end

    test "чужой адрес — http и https, имя сервера в ASCII, без имени и пароля" do
      assert {:ok, true, _} = ShortLinks.check_target({:url, "https://example.com/a?b=c#d"})
      assert {:ok, true, _} = ShortLinks.check_target({:url, "http://192.168.1.2:8080/"})
      assert {:ok, true, _} = ShortLinks.check_target({:url, "https://xn--e1afmkfd.xn--p1ai/"})

      for url <- [
            "javascript:alert(1)",
            "data:text/html,hi",
            "ftp://example.com/",
            "https://user:pass@example.com/",
            "https://user@example.com/",
            "https:///nohost",
            "https://пример.рф/",
            "https://example.com/a b",
            "/channels/1",
            "https://localhost/s/ABCDEFGH",
            "https://LOCALHOST/d/ABCDEFGHJKMN"
          ] do
        assert {:error, %Error{code: :invalid_argument}} = ShortLinks.check_target({:url, url}),
               "#{inspect(url)} прошёл"
      end
    end

    test "не длиннее 2048 знаков" do
      long = "/" <> String.duplicate("a", 2048)

      assert {:error, %Error{field_violations: [%{reason: :too_long}]}} =
               ShortLinks.check_target({:path, long})

      assert {:error, %Error{field_violations: [%{field: "target"}]}} =
               ShortLinks.check_target(nil)
    end
  end

  describe "создание" do
    test "свой адрес — без срока; та же цель того же человека — та же ссылка" do
      alice = user!()
      bob = user!()

      assert {:ok, link, true} = ShortLinks.create(alice, {:path, "/channels/1/2/3"})
      assert String.length(link.code) == 8
      assert link.code =~ ~r/^[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{8}$/
      assert link.expires_at == nil
      refute link.external

      assert {:ok, same, false} = ShortLinks.create(alice, {:path, "/channels/1/2/3"})
      assert same.code == link.code

      assert {:ok, other, true} = ShortLinks.create(bob, {:path, "/channels/1/2/3"})
      assert other.code != link.code
    end

    test "чужой сайт — только когда администратор включил; срок 30 дней" do
      alice = user!()

      assert {:error, %Error{code: :failed_precondition, reason: :external_links_disabled}} =
               ShortLinks.create(alice, {:url, "https://example.com/"})

      external_links(true)

      assert {:ok, link, true} = ShortLinks.create(alice, {:url, "https://example.com/"})
      assert link.external
      days = DateTime.diff(link.expires_at, DateTime.utc_now(), :day)
      assert days in 29..30
    end

    test "живых ссылок у человека — до 500; просроченные не считаются" do
      alice = user!()
      now = DateTime.utc_now()

      Repo.insert_all(
        ShortLink,
        for i <- 1..499 do
          %{
            code: "TEST#{String.pad_leading(Integer.to_string(i), 4, "0")}",
            author_id: alice,
            external: false,
            target: "/channels/#{i}",
            inserted_at: now
          }
        end
      )

      assert {:ok, _, true} = ShortLinks.create(alice, {:path, "/channels/500"})

      assert {:error, %Error{code: :limit_exceeded, reason: :short_link_limit} = error} =
               ShortLinks.create(alice, {:path, "/channels/501"})

      assert error.params == %{"max" => "500"}

      # Та же цель — прежняя ссылка и при пределе.
      assert {:ok, _, false} = ShortLinks.create(alice, {:path, "/channels/500"})

      Repo.update_all(from(l in ShortLink, where: l.code == "TEST0001"),
        set: [expires_at: DateTime.add(now, -1, :second)]
      )

      assert {:ok, _, true} = ShortLinks.create(alice, {:path, "/channels/501"})
    end

    test "просроченная ссылка на ту же цель — новая" do
      alice = user!()
      external_links(true)
      {:ok, old, true} = ShortLinks.create(alice, {:url, "https://example.com/"})
      expire!(old.code)

      assert {:error, %Error{code: :not_found}} = ShortLinks.resolve(old.code)
      assert {:ok, fresh, true} = ShortLinks.create(alice, {:url, "https://example.com/"})
      assert fresh.code != old.code
    end
  end

  describe "разворачивание, список, удаление" do
    test "код — в любом регистре и с разделителями" do
      alice = user!()
      {:ok, link, true} = ShortLinks.create(alice, {:path, "/channels/1"})
      <<a::binary-size(4), b::binary-size(4)>> = link.code

      assert {:ok, %ShortLink{target: "/channels/1"}} =
               ShortLinks.resolve(String.downcase(a) <> "-" <> b)

      assert {:error, %Error{code: :not_found}} = ShortLinks.resolve("AAAAAAAA")
      assert {:error, %Error{code: :not_found}} = ShortLinks.resolve("not a code")
    end

    test "список — свои живые, новые первыми" do
      alice = user!()
      bob = user!()
      external_links(true)
      {:ok, first, _} = ShortLinks.create(alice, {:path, "/channels/1"})
      {:ok, second, _} = ShortLinks.create(alice, {:url, "https://example.com/"})
      {:ok, _, _} = ShortLinks.create(bob, {:path, "/channels/2"})
      {:ok, gone, _} = ShortLinks.create(alice, {:url, "https://example.org/"})
      expire!(gone.code)

      assert Enum.map(ShortLinks.list(alice), & &1.code) == [second.code, first.code]
    end

    test "удаляет автор; чужую — нет, и ответ тот же" do
      alice = user!()
      bob = user!()
      {:ok, link, _} = ShortLinks.create(alice, {:path, "/channels/1"})

      assert :ok = ShortLinks.delete(bob, link.code)
      assert {:ok, _} = ShortLinks.resolve(link.code)

      assert :ok = ShortLinks.delete(alice, String.downcase(link.code))
      assert {:error, _} = ShortLinks.resolve(link.code)
      assert :ok = ShortLinks.delete(alice, "AAAAAAAA")
    end

    test "уборка — только просроченные" do
      alice = user!()
      external_links(true)
      {:ok, keep, _} = ShortLinks.create(alice, {:path, "/channels/1"})
      {:ok, old, _} = ShortLinks.create(alice, {:url, "https://example.com/"})
      expire!(old.code)

      assert ShortLinks.sweep() == 1
      assert {:ok, _} = ShortLinks.resolve(keep.code)
      assert Repo.get(ShortLink, old.code) == nil
    end
  end

  describe "администратор" do
    test "список с автором и поиском; удаление — в журнал с сайтом, без адреса" do
      alice = user!("alice")
      admin = user!()
      external_links(true)
      {:ok, own, _} = ShortLinks.create(alice, {:path, "/channels/1"})
      {:ok, evil, _} = ShortLinks.create(alice, {:url, "https://evil.example/login?x=1"})

      assert [%{code: code, username: "alice", external: true}] =
               ShortLinks.admin_list(query: "evil.example")

      assert code == evil.code
      assert [%{code: ^code}] = ShortLinks.admin_list(query: String.downcase(evil.code))
      assert length(ShortLinks.admin_list(author_id: alice)) == 2
      assert %{total: 2, external: 1} = ShortLinks.counts()

      assert :ok = ShortLinks.admin_delete({:panel, admin}, evil.code)

      assert {:error, %Error{code: :not_found}} =
               ShortLinks.admin_delete({:panel, admin}, evil.code)

      [entry] = Audit.entries(:instance, kind: "short_link.delete")
      assert entry.actor_id == admin
      assert entry.target_id == alice
      assert entry.changes == %{"code" => [evil.code, nil], "site" => ["evil.example", nil]}

      assert {:ok, 1} = ShortLinks.admin_delete_all({:panel, admin}, alice)
      assert {:error, _} = ShortLinks.resolve(own.code)

      assert [%{changes: %{"links" => [1, 0]}}] =
               Audit.entries(:instance, kind: "short_link.delete_all")
    end
  end

  defp user!(username \\ nil) do
    id = Kitsulan.Snowflake.next_id()

    Repo.insert!(%Kitsulan.Identity.User{
      id: id,
      username: username || "u#{System.unique_integer([:positive])}",
      display_name: ""
    })

    id
  end

  defp external_links(on) do
    Repo.update_all(from(s in Settings, where: s.id == 1), set: [external_short_links: on])
    Kitsulan.Instance.settings_changed()
  end

  defp expire!(code) do
    Repo.update_all(from(l in ShortLink, where: l.code == ^code),
      set: [expires_at: DateTime.add(DateTime.utc_now(), -1, :second)]
    )
  end
end
