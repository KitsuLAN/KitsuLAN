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
  alias KitsulanWeb.Rpc.{HomeService, MessageService, RelationshipService, SettingsService}

  # Вид мутации → команда Connect: тот же обработчик и та же проверка прав
  # (`auth` в объявлении `rpc`), что у её вызова по HTTP.
  @handlers %{
    send_message: {MessageService, "SendMessage"},
    edit_message: {MessageService, "EditMessage"},
    delete_messages: {MessageService, "DeleteMessages"},
    add_reaction: {MessageService, "AddReaction"},
    remove_reaction: {MessageService, "RemoveReaction"},
    pin_message: {MessageService, "PinMessage"},
    unpin_message: {MessageService, "UnpinMessage"},
    ack_read: {MessageService, "AckRead"},
    set_user_settings: {SettingsService, "SetUserSettings"},
    set_notification_settings: {SettingsService, "SetNotificationSettings"},
    set_blocked: {RelationshipService, "SetBlocked"},
    ack_home: {HomeService, "AckHome"}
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
    {module, method} = Map.fetch!(@handlers, kind)
    {:ok, rpc} = module.__connect_rpc__(method)

    if too_old?(mutation.issued_at_ms) do
      {:error,
       Error.invalid("issued_at_ms", "мутация старше срока журнала — сначала получите снимок")}
    else
      with :ok <- Connect.authorize(rpc.auth, context.user),
           do: apply(module, rpc.function, [request, context])
    end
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
