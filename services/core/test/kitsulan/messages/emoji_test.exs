defmodule Kitsulan.Messages.EmojiTest do
  use ExUnit.Case, async: true

  alias Kitsulan.Messages.Emoji

  test "Unicode-эмодзи: одиночные, с вариантом, тоном, ZWJ, флаги, кнопки, теги" do
    for emoji <-
          ~w(👍 ❤ ❤️ 👍🏽 👨‍👩‍👧‍👦 🧑🏻‍💻 🏳️‍🌈 🇷🇺 🇺🇳 #️⃣ 1️⃣ *⃣ 🏴󠁧󠁢󠁥󠁮󠁧󠁿 © ™️ 〰️ 🫠 🀄) do
      assert Emoji.valid?(emoji), emoji
    end
  end

  test "не эмодзи: текст, свои эмодзи, несколько графем, одиночные модификаторы" do
    for text <-
          [
            "",
            "a",
            "1",
            "#",
            "ab",
            ":smile:",
            "<:fox:123>",
            "👍👍",
            "👍 ",
            " 👍",
            "🇷",
            "🏽",
            "‍",
            "️",
            "👍‍",
            "я",
            String.duplicate("👍", 20),
            <<0xFF>>,
            nil,
            42
          ] do
      refute Emoji.valid?(text), inspect(text)
    end
  end

  test "отказ — нарушение поля emoji" do
    assert {:ok, "🦊"} = Emoji.check("🦊")

    assert {:error,
            %Kitsulan.Error{code: :invalid_argument, field_violations: [%{field: "emoji"}]}} =
             Emoji.check("fox")
  end
end
