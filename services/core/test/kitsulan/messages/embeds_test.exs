defmodule Kitsulan.Messages.EmbedsTest do
  use ExUnit.Case, async: true

  alias Kitsulan.Messages.Embeds

  test "links in text order, once, at most five" do
    text = "https://a.example/1 и снова https://a.example/1, потом http://b.example/x?y=1#z"
    assert Embeds.urls(text) == ["https://a.example/1", "http://b.example/x?y=1#z"]

    many = Enum.map_join(1..7, " ", &"https://#{&1}.example/")
    assert length(Embeds.urls(many)) == 5
  end

  test "punctuation after a link is not part of it; a parenthesis opened in it is" do
    assert Embeds.urls("смотри https://a.example/page.") == ["https://a.example/page"]
    assert Embeds.urls("(https://a.example/x)") == ["https://a.example/x"]

    assert Embeds.urls("https://ru.wikipedia.org/wiki/Лиса_(значения)!") ==
             ["https://ru.wikipedia.org/wiki/Лиса_(значения)"]

    assert Embeds.urls("[текст](https://a.example/masked)") == ["https://a.example/masked"]
  end

  test "code, spoilers and <…> are not unfurled; logins and other schemes are not links" do
    text = """
    `https://a.example/inline` ||https://a.example/spoiler|| <https://a.example/quiet>
    ```
    https://a.example/fenced
    ```
    ftp://a.example/file https://user:pw@a.example/ https://a.example/shown
    """

    assert Embeds.urls(text) == ["https://a.example/shown"]
  end

  test "an edit keeps the previews of links still in the text, in its order" do
    a = %{"url" => "https://a.example/"}
    b = %{"url" => "https://b.example/"}
    assert Embeds.kept([a, b], "https://b.example/ и https://a.example/") == [b, a]
    assert Embeds.kept([a, b], "только https://b.example/") == [b]
    assert Embeds.kept([a, b], "без ссылок") == []
  end
end
