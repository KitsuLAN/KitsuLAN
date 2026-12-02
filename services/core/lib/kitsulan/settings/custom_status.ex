defmodule Kitsulan.Settings.CustomStatus do
  @moduledoc """
  Статус-текст (Р293): текст, эмодзи и срок. Хранится в настройках аккаунта (поле
  `custom_status`, `Kitsulan.Settings.AccountFields`), а виден в присутствии
  (`Kitsulan.Presence`) — тем, кому виден статус человека; у невидимки — никому, кроме него самого.

  Эмодзи — Unicode или свой эмодзи сообщества, где человек состоит (Р61): его ядро приводит к
  имени и анимации из сообщества (`own/2`). Погасший по сроку статус ядро не отдаёт ни в
  настройках, ни в присутствии (`live/1`), но и не стирает: кто его уже видит, гасит его сам по
  времени, как клиент Fluxer.
  """

  alias Kitsulan.Error
  alias Kitsulan.Guilds.Emojis
  alias Kitsulan.Messages.Emoji

  @type t :: %{text: String.t(), emoji: String.t(), expires_at_ms: non_neg_integer()}

  # Как у Fluxer.
  @max_text 128

  @doc """
  Вид значения для `AccountFields`: `nil` (убрать) или текст до #{@max_text} символов, эмодзи
  Unicode или `<:name:id>` и срок не меньше нуля.
  """
  @spec check(term()) :: :ok | {:invalid, String.t()} | {:limit, String.t(), pos_integer()}
  def check(nil), do: :ok

  def check(%{text: text, emoji: emoji, expires_at_ms: expires})
      when is_binary(text) and is_binary(emoji) and is_integer(expires) do
    cond do
      not String.valid?(text) ->
        {:invalid, "текст — не UTF-8"}

      String.length(text) > @max_text ->
        {:limit, "текст длиннее #{@max_text} символов", @max_text}

      expires < 0 ->
        {:invalid, "срок не может быть отрицательным"}

      not emoji?(emoji) ->
        {:invalid, "эмодзи — Unicode или свой эмодзи сообщества"}

      true ->
        :ok
    end
  end

  def check(_value), do: {:invalid, "значение не того вида"}

  defp emoji?(""), do: true
  defp emoji?(emoji), do: Emoji.valid?(emoji) or Emojis.custom_id(emoji) != :not_custom

  @doc """
  Статус человека перед записью: текст без пробелов по краям, свой эмодзи — по эмодзи из
  сообщества, если человек может его ставить (Р61). Без текста и эмодзи — `nil`: статуса нет.
  Значение уже прошло `check/1`.
  """
  @spec own(t() | nil, non_neg_integer()) :: {:ok, t() | nil} | {:error, Error.t()}
  def own(nil, _user_id), do: {:ok, nil}

  def own(status, user_id) do
    text = String.trim(status.text)

    with {:ok, emoji} <- own_emoji(status.emoji, user_id) do
      if text == "" and emoji == "",
        do: {:ok, nil},
        else: {:ok, %{status | text: text, emoji: emoji}}
    end
  end

  defp own_emoji(emoji, user_id) do
    case Emojis.reaction_key(emoji, user_id) do
      {:ok, markup} ->
        {:ok, markup}

      :not_custom ->
        {:ok, emoji}

      {:error, _} ->
        {:error,
         Error.invalid("custom_status", "такого эмодзи нет или вы не состоите в его сообществе")}
    end
  end

  @doc "Статус, который ещё не погас; погасший и пустой — `nil`."
  @spec live(t() | nil, integer()) :: t() | nil
  def live(status, now_ms \\ System.os_time(:millisecond))
  def live(nil, _now_ms), do: nil
  def live(%{expires_at_ms: expires}, now_ms) when expires != 0 and expires <= now_ms, do: nil
  def live(status, _now_ms), do: status
end
