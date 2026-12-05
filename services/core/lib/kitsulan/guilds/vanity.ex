defmodule Kitsulan.Guilds.Vanity do
  @moduledoc """
  Свой адрес сообщества (паритет 2.3, Р364) — постоянный инвайт с кодом, который выбрало сообщество
  (`Invite.vanity`).

  Код — как у Fluxer: строчные латинские буквы, цифры и дефисы внутри, 2–32 символа; регистр и пробелы по
  краям не важны. Обычный код инвайта набирается без учёта регистра и дефиса (`Kitsulan.Secret`), поэтому
  адрес, который читается как обычный код (10 символов его алфавита), не годится: ссылку нельзя было бы
  понять однозначно.
  """

  alias Kitsulan.{Error, Secret}

  @min 2
  @max 32
  @format ~r/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/
  @invite_like ~r/^[0-9A-HJKMNP-TV-Z]{10}$/

  @doc "Код, как его хранят: строчными, без пробелов по краям."
  @spec normalize(String.t()) :: String.t()
  def normalize(code), do: code |> String.trim() |> String.downcase()

  @doc "Годится ли код для адреса; пусто — убрать адрес (`nil`)."
  @spec check(String.t()) :: {:ok, String.t() | nil} | {:error, Error.t()}
  def check(code) do
    code = normalize(code)
    length = String.length(code)

    cond do
      code == "" ->
        {:ok, nil}

      length < @min ->
        {:error,
         Error.invalid("code", "адрес: не короче #{@min} символов",
           reason: :too_short,
           params: %{min: @min, unit: :chars}
         )}

      length > @max ->
        {:error,
         Error.invalid("code", "адрес: не длиннее #{@max} символов",
           reason: :too_long,
           params: %{max: @max, unit: :chars}
         )}

      not Regex.match?(@format, code) ->
        {:error,
         Error.invalid("code", "адрес: латинские буквы, цифры и дефисы внутри",
           reason: :bad_format
         )}

      Regex.match?(@invite_like, Secret.normalize_code(code)) ->
        {:error,
         Error.invalid("code", "адрес читается как обычный код приглашения", reason: :not_allowed)}

      true ->
        {:ok, code}
    end
  end

  @doc "Адрес занят другим сообществом."
  @spec taken() :: Error.t()
  def taken do
    Error.new(:already_exists, "адрес занят другим сообществом",
      reason: :vanity_code_taken,
      field_violations: [Error.violation("code", "адрес занят", reason: :taken)]
    )
  end
end
