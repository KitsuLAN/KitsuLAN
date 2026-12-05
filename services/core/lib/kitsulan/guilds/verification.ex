defmodule Kitsulan.Guilds.Verification do
  @moduledoc """
  Уровень проверки сообщества (паритет 2.3, Р364) — как у Fluxer: кто без ролей может писать в сообществе и в его
  ветках.

  - `:none` — все;
  - `:low` — учётная запись с паролем или ключом доступа; такая у всех, пока у KitsuLAN нет почты (4.1);
  - `:medium` — и учётной записи не меньше 5 минут;
  - `:high` — и в сообществе не меньше 10 минут.

  Владелец и участники хоть с одной ролью проверку не проходят.
  """
  alias Kitsulan.{Error, Snowflake}
  alias Kitsulan.Guilds.{Permissions, State}

  @levels [:none, :low, :medium, :high]
  @account_age_ms 5 * 60_000
  @membership_age_ms 10 * 60_000

  @doc "Уровни по возрастанию."
  @spec levels() :: [atom()]
  def levels, do: @levels

  @doc "Может ли участник писать по уровню проверки сообщества."
  @spec check(State.t(), non_neg_integer(), integer()) :: :ok | {:error, Error.t()}
  def check(%State{guild: guild} = state, actor, now_ms \\ System.os_time(:millisecond)) do
    member = state.members[actor]

    cond do
      guild.verification_level in [:none, :low] ->
        :ok

      member == nil or member.role_ids != [] or Permissions.owner?(state, actor) ->
        :ok

      account_wait(actor, now_ms) > 0 ->
        {:error, account_too_new()}

      guild.verification_level == :high and membership_wait(member, now_ms) > 0 ->
        {:error, membership_too_new()}

      true ->
        :ok
    end
  end

  defp account_wait(user_id, now_ms),
    do: Snowflake.parse(user_id).unix_ms + @account_age_ms - now_ms

  defp membership_wait(%{joined_at: nil}, _now_ms), do: 0

  defp membership_wait(%{joined_at: joined_at}, now_ms),
    do: DateTime.to_unix(joined_at, :millisecond) + @membership_age_ms - now_ms

  defp account_too_new,
    do:
      Error.new(:permission_denied, "писать в сообществе можно через 5 минут после регистрации",
        reason: :account_too_new
      )

  defp membership_too_new,
    do:
      Error.new(:permission_denied, "писать в сообществе можно через 10 минут после вступления",
        reason: :membership_too_new
      )
end
