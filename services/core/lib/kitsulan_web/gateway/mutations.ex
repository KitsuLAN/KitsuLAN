defmodule KitsulanWeb.Gateway.Mutations do
  @moduledoc """
  Мутации шлюза (Ш5.3г, Р89, Р104): запрос существующей команды в конверте с
  id. Выполняет тот же обработчик, что у вызова по HTTP (`KitsulanWeb.Rpc.*`),
  — логика команды одна. Ответ (`MutationResult`) запоминается на срок
  журнала (`Kitsulan.Mutations`): повтор после обрыва получает его, не
  выполняя команду снова.

  Мутации одного соединения выполняются по порядку — в его процессе.
  """

  alias Kitsulan.{Error, Instance, Mutations}
  alias Kitsulan.Gateway.V1, as: GW
  alias KitsulanWeb.Connect
  alias KitsulanWeb.Connect.Context
  alias KitsulanWeb.Rpc.{MessageService, RelationshipService, SettingsService}

  # Вид мутации → обработчик команды (тот же, что у Connect).
  @handlers %{
    send_message: {MessageService, :send_message},
    edit_message: {MessageService, :edit_message},
    delete_messages: {MessageService, :delete_messages},
    add_reaction: {MessageService, :add_reaction},
    remove_reaction: {MessageService, :remove_reaction},
    pin_message: {MessageService, :pin_message},
    unpin_message: {MessageService, :unpin_message},
    ack_read: {MessageService, :ack_read},
    set_user_settings: {SettingsService, :set_user_settings},
    set_notification_settings: {SettingsService, :set_notification_settings},
    set_blocked: {RelationshipService, :set_blocked}
  }

  @doc "Выполнить мутацию или отдать сохранённый ответ."
  @spec run(GW.Mutation.t(), Context.t()) :: GW.MutationResult.t()
  def run(%GW.Mutation{kind: nil} = mutation, _context),
    do: result(mutation, {:error, Error.invalid("kind", "мутация без команды")})

  def run(%GW.Mutation{kind: {kind, request}} = mutation, %Context{user: user} = context) do
    case Mutations.replay(user.id, mutation.client_id, mutation.mutation_id) do
      nil ->
        result = result(mutation, execute(kind, request, mutation, context))
        encoded = GW.MutationResult.encode(result)
        Mutations.record!(user.id, mutation.client_id, mutation.mutation_id, kind, encoded)
        result

      saved ->
        GW.MutationResult.decode(saved)
    end
  end

  # Старше срока журнала — отказ: такой клиент сначала получает снимок (Р89).
  defp execute(kind, request, mutation, context) do
    {module, function} = Map.fetch!(@handlers, kind)

    if too_old?(mutation.issued_at_ms),
      do:
        {:error,
         Error.invalid("issued_at_ms", "мутация старше срока журнала — сначала получите снимок")},
      else: apply(module, function, [request, context])
  end

  defp too_old?(issued_at_ms) when issued_at_ms <= 0, do: false

  defp too_old?(issued_at_ms) do
    days = Instance.settings().change_log_days
    issued_at_ms < System.os_time(:millisecond) - days * 86_400_000
  end

  defp result(mutation, {:ok, %response_module{} = response}) do
    %GW.MutationResult{
      mutation_id: mutation.mutation_id,
      response: response_module.encode(response)
    }
  end

  defp result(mutation, {:error, %Error{} = error}) do
    %GW.MutationResult{
      mutation_id: mutation.mutation_id,
      error: Connect.error_proto(error),
      details:
        for(
          %detail_module{} = detail <- error.details,
          do: %GW.ErrorDetail{
            type: detail_module.full_name(),
            value: detail_module.encode(detail)
          }
        )
    }
  end
end
