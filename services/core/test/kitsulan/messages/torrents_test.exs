defmodule Kitsulan.Messages.TorrentsTest do
  use ExUnit.Case, async: true

  alias Kitsulan.Messages.Torrents

  @v1 String.duplicate("ab", 20)
  @v2 String.duplicate("cd", 32)

  test "magnet links: v1 hex or base32, v2 multihash, name; code and junk are skipped" do
    base32 = Base.encode32(Base.decode16!(@v1, case: :lower))

    text = """
    фильм magnet:?xt=urn:btih:#{String.upcase(@v1)}&dn=%D0%A4%D0%B8%D0%BB%D1%8C%D0%BC+2020&tr=udp%3A%2F%2Fx
    [гибрид](magnet:?xt=urn:btih:#{base32}&xt=urn:btmh:1220#{@v2}&dn=Hybrid)
    `magnet:?xt=urn:btih:#{String.duplicate("1", 40)}`
    ```
    magnet:?xt=urn:btih:#{String.duplicate("2", 40)}
    ```
    magnet:?xt=urn:btih:short magnet:?dn=nothing
    """

    assert [
             %{"v1" => @v1, "name" => "Фильм 2020", "size" => 0, "files" => 0} = first,
             %{"v1" => @v1, "v2" => @v2, "name" => "Hybrid"}
           ] = Torrents.magnets(text)

    refute Map.has_key?(first, "v2")
    refute Map.has_key?(first, "attachment")
  end

  test "collect: .torrent attachments first, private ones skipped, one torrent once, at most 10" do
    attachments = [
      %{
        "blake3" => "f1",
        "torrent" => %{"v1" => @v1, "v2" => @v2, "name" => "a", "size" => 5, "files" => 2}
      },
      %{"blake3" => "f2", "torrent" => %{"v1" => String.duplicate("ee", 20), "private" => true}},
      %{"blake3" => "f3"},
      # Только v1 и только v2 — тоже торренты.
      %{"blake3" => "f4", "torrent" => %{"v1" => String.duplicate("44", 20), "private" => false}},
      %{"blake3" => "f5", "torrent" => %{"v2" => String.duplicate("55", 32)}}
    ]

    # Та же раздача magnet-ссылкой (только v2) — второй раз не берётся.
    assert [
             %{"attachment" => "f1", "size" => 5, "files" => 2},
             %{"attachment" => "f4"} = v1_only,
             %{"attachment" => "f5"} = v2_only,
             %{"v1" => other}
           ] =
             Torrents.collect(
               attachments,
               "magnet:?xt=urn:btmh:1220#{@v2} magnet:?xt=urn:btih:#{String.duplicate("12", 20)}"
             )

    assert other == String.duplicate("12", 20)
    refute Map.has_key?(v1_only, "v2")
    refute Map.has_key?(v2_only, "v1")

    many =
      for n <- 1..12,
          do: "magnet:?xt=urn:btih:" <> String.pad_leading(Integer.to_string(n, 16), 40, "0")

    assert length(Torrents.collect([], Enum.join(many, " "))) == Torrents.max()
  end

  test "edited: files stay; without the right, only links already tracked stay" do
    file = %{"v1" => @v1, "name" => "a", "size" => 1, "files" => 1, "attachment" => "f1"}
    old = %{"v1" => String.duplicate("11", 20), "name" => "", "size" => 0, "files" => 0}
    new_link = "magnet:?xt=urn:btih:" <> String.duplicate("22", 20)
    old_link = "magnet:?xt=urn:btih:" <> old["v1"]

    assert [^file, %{"v1" => _}, %{"v1" => _}] =
             Torrents.edited([file, old], "#{old_link} #{new_link}", true)

    assert [^file, ^old] = Torrents.edited([file, old], "#{old_link} #{new_link}", false)
    assert [^file] = Torrents.edited([file, old], "без ссылок", true)
  end

  test "swarm and announce hashes: v1, or the start of v2" do
    v2_only = %{"v2" => @v2}
    assert Torrents.swarm(%{"v1" => @v1, "v2" => @v2}) == Base.decode16!(@v1, case: :lower)
    assert Torrents.swarm(v2_only) == binary_part(Base.decode16!(@v2, case: :lower), 0, 20)
    assert length(Torrents.announced(%{"v1" => @v1, "v2" => @v2})) == 2

    assert Torrents.without_attachment(
             [%{"v1" => @v1, "attachment" => "f1"}, v2_only],
             [%{"blake3" => "f2"}]
           ) == [v2_only]
  end
end
