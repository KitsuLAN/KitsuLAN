defmodule KitsulanWeb.Gateway.Mutations do
  @moduledoc """
  Мутации шлюза (Ш5.3г, Р89, Р104): запрос существующей команды в конверте с
  id. Выполняет тот же обработчик, что у вызова по HTTP (`KitsulanWeb.Rpc.*`),
  — логика команды одна. Мутация занимается до исполнения, ответ
  (`MutationResult`) запоминается на срок журнала (`Kitsulan.Mutations`):
  повтор после обрыва получает его, не выполняя команду снова, копия по
  другому соединению ждёт ответа первой. Тот же id с другим телом — отказ.

  Мутации одного соединения выполняются по порядку — в его процессе.
  """

  alias Kitsulan.{Error, Instance, Mutations, Secret}
  alias Kitsulan.Gateway.V1, as: GW
  alias KitsulanWeb.Connect
  alias KitsulanWeb.Connect.Context

  alias KitsulanWeb.Rpc.{
    HomeService,
    Limits,
    MessageService,
    RelationshipService,
    SettingsService
  }

  # Вид мутации → команда Connect: тот же обработчик и та же проверка прав
  # (`auth` в объявлении `rpc`), что у её вызова по HTTP.
  @handlers %{
    send_message: {MessageService, "SendMessage"},
    edit_message: {MessageService, "EditMessage"},
    delete_messages: {MessageService, "DeleteMessages"},
    add_reaction: {MessageService, "AddReaction"},
    remove_reaction: {MessageService, "RemoveReaction"},
    clear_reactions: {MessageService, "ClearReactions"},
    pin_message: {MessageService, "PinMessage"},
    unpin_message: {MessageService, "UnpinMessage"},
    suppress_embeds: {MessageService, "SuppressEmbeds"},
    edit_attachment: {MessageService, "EditAttachment"},
    delete_attachment: {MessageService, "DeleteAttachment"},
    pin_attachment_to_node: {MessageService, "PinAttachmentToNode"},
    ack_read: {MessageService, "AckRead"},
    set_user_settings: {SettingsService, "SetUserSettings"},
    set_notification_settings: {SettingsService, "SetNotificationSettings"},
    set_blocked: {RelationshipService, "SetBlocked"},
    ack_home: {HomeService, "AckHome"}
  }

  # Как часто копия смотрит, ответила ли первая (заявку освобождают через 30 с).
  @wait_ms 50

  @doc "Выполнить мутацию или отдать сохранённый ответ."
  @spec run(GW.Mutation.t(), Context.t()) :: GW.MutationResult.t()
  def run(%GW.Mutation{kind: nil} = mutation, _context),
    do: result(mutation, {:error, Error.invalid("kind", "мутация без команды")})

  def run(%GW.Mutation{kind: {kind, %module{} = request}} = mutation, %Context{} = context) do
    hash = Secret.hash([Atom.to_string(kind), module.encode(request)])
    settle(mutation, kind, request, hash, context)
  end

  # Заявка до исполнения: выполняет один, повторы получают его ответ. Копия по
  # другому соединению, пришедшая, пока первая выполняется, ждёт её ответа —
  # клиент снимает мутацию с очереди по любому ответу, ошибка «ещё выполняется»
  # показала бы человеку отказ.
  defp settle(mutation, kind, request, hash, context) do
    %{user: user} = context
    key = {user.id, mutation.client_id, mutation.mutation_id}

    case Mutations.claim(user.id, mutation.client_id, mutation.mutation_id, kind, hash) do
      :claimed ->
        # Предел частоты (Р150) — после заявки: повтор выполненной его не тратит.
        # Отказ не запоминается: ядро клиента подождёт и пришлёт мутацию снова.
        case Limits.command(rpc(kind).limit, user.id) do
          :ok ->
            result = result(mutation, execute_claimed(key, kind, request, mutation, context))

            Mutations.complete(
              user.id,
              mutation.client_id,
              mutation.mutation_id,
              GW.MutationResult.encode(result)
            )

            result

          {:error, _} = limited ->
            Mutations.release(user.id, mutation.client_id, mutation.mutation_id)
            result(mutation, limited)
        end

      {:replay, saved} ->
        GW.MutationResult.decode(saved)

      :in_progress ->
        Process.sleep(@wait_ms)
        settle(mutation, kind, request, hash, context)

      :mismatch ->
        result(
          mutation,
          {:error, Error.invalid("mutation_id", "этот id уже занят другой мутацией")}
        )
    end
  end

  # Команда упала, не ответив, — заявку освободить, чтобы повтор выполнился.
  defp execute_claimed({user_id, client_id, mutation_id}, kind, request, mutation, context) do
    execute(kind, request, mutation, context)
  rescue
    exception ->
      Mutations.release(user_id, client_id, mutation_id)
      reraise exception, __STACKTRACE__
  end

  # Старше срока журнала — отказ: такой клиент сначала получает снимок (Р89).
  defp rpc(kind) do
    {module, method} = Map.fetch!(@handlers, kind)
    {:ok, rpc} = module.__connect_rpc__(method)
    rpc
  end

  defp execute(kind, request, mutation, context) do
    {module, _method} = Map.fetch!(@handlers, kind)
    rpc = rpc(kind)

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
    error = Connect.stamp(error)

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
