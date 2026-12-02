defmodule Kitsulan.Identity.Attempts do
  @moduledoc """
  Перебор (Р151): неудачи подряд у способа входа и пауза после них — у пароля и у кода из приложения
  (Ш5.5а) свои. После `@free_attempts` неудач — минута, дальше вдвое с каждой неудачей до часа.
  Учётная запись не запирается: чужой не может закрыть вход владельцу навсегда, а коды
  восстановления паузой не закрыты. Счётчик — в строке способа входа (`credentials`).
  """

  import Ecto.Query

  alias Kitsulan.{Error, Repo}
  alias Kitsulan.Identity.Credential

  @free_attempts 10
  @first_pause_ms 60_000
  @max_pause_ms 60 * 60_000

  @doc "Пауза после стольких неудач подряд, мс."
  @spec pause_ms(non_neg_integer()) :: non_neg_integer()
  def pause_ms(failures) when failures < @free_attempts, do: 0

  def pause_ms(failures),
    do: min(@first_pause_ms * Integer.pow(2, min(failures - @free_attempts, 10)), @max_pause_ms)

  @doc "Сколько ещё идёт пауза, мс; 0 — пробовать можно."
  @spec paused_ms(Credential.t()) :: non_neg_integer()
  def paused_ms(%Credential{locked_until: nil}), do: 0

  def paused_ms(%Credential{locked_until: until}),
    do: max(DateTime.diff(until, DateTime.utc_now(), :millisecond), 0)

  @doc "Ошибка «подождите» с временем до конца паузы."
  @spec paused_error(Credential.t()) :: Error.t()
  def paused_error(credential) do
    Error.new(:rate_limited, "слишком много неудачных попыток входа, повторите позже",
      reason: :login_paused,
      retry_after_ms: paused_ms(credential),
      rate_limit_scope: :command
    )
  end

  @doc "Неудача — счётчик атомарно; с десятой — пауза от нового значения."
  @spec count_failure(Credential.t()) :: :ok
  def count_failure(credential) do
    {1, [failures]} =
      Repo.update_all(
        from(c in Credential, where: c.id == ^credential.id, select: c.failed_attempts),
        inc: [failed_attempts: 1]
      )

    case pause_ms(failures) do
      0 ->
        :ok

      pause ->
        until = DateTime.add(DateTime.utc_now(), pause, :millisecond)

        Repo.update_all(from(c in Credential, where: c.id == ^credential.id),
          set: [locked_until: until]
        )

        :ok
    end
  end
end
