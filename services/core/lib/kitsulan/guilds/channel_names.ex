defmodule Kitsulan.Guilds.ChannelNames do
  @moduledoc """
  Правила имён каналов (паритет 2.3, Р364) — как у Fluxer (`ChannelNameType`): без «гибких имён» у сообщества
  имя текстового канала, новостей, форума и медиаканала приводится к виду `общий-чат`.

  - убираются перевод страницы и знак смены направления письма (U+202E), края обрезаются;
  - строчные буквы, пробелы подряд — один `-`;
  - убираются пробел и ``!"#$%&'()*+,/:;<=>?@[\\]^`{|}~``;
  - пусто — `-`.

  Выключили «гибкие имена» — по этим правилам переименовываются и существующие каналы. Голосовые каналы и
  категории называются как угодно.
  """

  @disallowed String.graphemes(" !\"#$%&'()*+,/:;<=>?@[\\]^`{|}~")
  @stripped ["\f", <<0x202E::utf8>>]

  @doc "Виды каналов, к именам которых применяются правила."
  @spec ruled?(atom()) :: boolean()
  def ruled?(kind), do: kind in [:text, :news, :forum, :media]

  @doc "Имя по правилам Fluxer."
  @spec normalize(String.t()) :: String.t()
  def normalize(name) do
    name
    |> String.replace(@stripped, "")
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/\s+/u, "-")
    |> String.graphemes()
    |> Enum.reject(&(&1 in @disallowed))
    |> Enum.join()
    |> case do
      "" -> "-"
      normalized -> normalized
    end
  end

  @doc "Имя канала вида `kind` в сообществе `guild`: без «гибких имён» — по правилам."
  @spec fit(map(), atom(), String.t()) :: String.t()
  def fit(guild, kind, name) do
    if ruled?(kind) and not guild.flexible_channel_names, do: normalize(name), else: name
  end
end
