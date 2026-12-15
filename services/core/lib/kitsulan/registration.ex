defmodule Kitsulan.Registration do
  @moduledoc """
  Регистрация по правилам инстанса и первоначальная настройка. Связывает
  `Kitsulan.Instance` (режим регистрации, приглашения, код настройки) и
  `Kitsulan.Identity` (учётная запись), чтобы те не зависели друг от друга.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Kitsulan.{Error, Guilds, Identity, Instance, Repo}
  alias Kitsulan.Instance.{SetupCode, Settings}

  @type account :: %{
          user: Kitsulan.Identity.User.t(),
          session: Identity.session(),
          recovery_codes: [String.t()]
        }

  @doc """
  Регистрация. До настройки инстанса и в режиме `:closed` — отказ.

  Приглашение (Р28) — код приглашения на инстанс или инвайта гильдии. По
  инвайту гильдии человек сразу становится её участником: учётная запись,
  трата инвайта и членство — одна транзакция в процессе гильдии. В режиме
  `:invite_only` приглашение обязательно, в `:open` — по желанию.
  """
  @spec register(map()) :: {:ok, account()} | {:error, Error.t()}
  def register(attrs) do
    settings = Instance.settings()
    code = attrs.instance_invite || ""

    cond do
      Instance.setup_required?(settings) ->
        {:error, Error.new(:permission_denied, "инстанс ещё не настроен")}

      settings.registration_mode == :closed ->
        {:error, Error.new(:permission_denied, "регистрация на инстансе закрыта")}

      Guilds.invite_guild_id(code) ->
        with {:ok, multi} <- Identity.account_multi(Multi.new(), attrs),
             {:ok, steps} <- Guilds.register_with_invite(code, multi) do
          {:ok, account(steps)}
        else
          {:error, %Error{code: :not_found}} -> {:error, invalid_invite()}
          {:error, %Error{}} = error -> error
        end

      settings.registration_mode == :invite_only ->
        base = Instance.spend_invite_multi(Multi.new(), code)

        with {:ok, multi} <- Identity.account_multi(base, attrs) do
          multi |> Repo.transaction() |> account_result()
        end

      true ->
        with {:ok, multi} <- Identity.account_multi(Multi.new(), attrs) do
          multi |> Repo.transaction() |> account_result()
        end
    end
  end

  @doc """
  Первоначальная настройка (Р27): проверка кода настройки, имя и режим
  инстанса, первый администратор. Строка настроек блокируется в транзакции —
  две одновременные настройки не пройдут обе.
  """
  @spec setup_instance(map()) ::
          {:ok, %{settings: Settings.t(), account: account()}} | {:error, Error.t()}
  def setup_instance(attrs) do
    registration = attrs.registration || :invite_only

    with :ok <- check_setup_code(attrs.setup_code),
         {:ok, changes} <-
           Instance.check_settings(%{name: attrs.instance_name, registration_mode: registration}),
         {:ok, multi} <- Identity.account_multi(lock_unconfigured(), attrs.admin, admin: true) do
      multi
      |> Multi.update(:configured, fn %{settings: settings} ->
        Ecto.Changeset.change(settings, [setup_completed_at: DateTime.utc_now()] ++ changes)
      end)
      |> Repo.transaction()
      |> case do
        {:ok, %{configured: settings} = steps} ->
          SetupCode.clear()
          Instance.settings_changed()
          {:ok, %{settings: settings, account: account(steps)}}

        {:error, :settings, :already_configured, _} ->
          {:error, already_configured()}

        {:error, step, reason, _} ->
          {:error, Identity.account_error(step, reason)}
      end
    end
  end

  defp check_setup_code(code) do
    cond do
      not Instance.setup_required?() -> {:error, already_configured()}
      SetupCode.valid?(code) -> :ok
      true -> {:error, Error.new(:permission_denied, "неверный код настройки")}
    end
  end

  defp lock_unconfigured do
    # Строка настроек существует: её создаёт Instance.settings/0 ещё при запуске.
    Multi.run(Multi.new(), :settings, fn repo, _ ->
      settings = Instance.settings()

      case repo.one(from s in Settings, where: s.id == ^settings.id, lock: "FOR UPDATE") do
        %Settings{setup_completed_at: nil} = locked -> {:ok, locked}
        %Settings{} -> {:error, :already_configured}
      end
    end)
  end

  defp account_result({:ok, steps}), do: {:ok, account(steps)}

  defp account_result({:error, :invite, :invalid, _}), do: {:error, invalid_invite()}

  defp account_result({:error, step, reason, _}),
    do: {:error, Identity.account_error(step, reason)}

  defp account(%{user: user, session: session, recovery_codes: codes}) do
    %{user: user, session: session, recovery_codes: codes}
  end

  defp invalid_invite do
    Error.new(:permission_denied, "приглашение недействительно",
      field_violations: [{"instance_invite", "приглашение недействительно или исчерпано"}]
    )
  end

  defp already_configured, do: Error.new(:permission_denied, "инстанс уже настроен")
end
