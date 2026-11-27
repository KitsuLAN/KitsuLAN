defmodule KitsulanWeb.Connect.Service do
  @moduledoc """
  Описание сервиса Connect: имя из `.proto` и таблица вызовов.

      defmodule KitsulanWeb.Rpc.IdentityService do
        use KitsulanWeb.Connect.Service, name: "kitsulan.identity.v1.IdentityService"

        rpc "Login", LoginRequest, LoginResponse, auth: :none
        def login(%LoginRequest{} = request, %Context{} = context), do: ...
      end

  Обработчик вызова `"Login"` — функция `login/2` модуля: принимает
  сообщение запроса и `KitsulanWeb.Connect.Context`, возвращает
  `{:ok, ответ}` или `{:error, %Kitsulan.Error{}}`.

  Параметры `rpc`:

  * `auth:` — `:required` (по умолчанию), `:none` или `:admin`;
  * `idempotency_key: true` — команда создаёт и принимает `Idempotency-Key`;
  * `limit:` — ведро частоты человека (Р150): `:messages`, `:changes` или
    `:none`. По умолчанию изменяющие команды — `:changes`, а читающие
    (`Get…`, `List…`, `Search…`) и вход без сессии — `:none`. Одно правило
    для вызова по HTTP и мутации по шлюзу (`KitsulanWeb.Rpc.Limits.command/2`).
  """

  defmacro __using__(opts) do
    quote do
      import KitsulanWeb.Connect.Service, only: [rpc: 3, rpc: 4]
      Module.register_attribute(__MODULE__, :connect_rpcs, accumulate: true)
      @connect_service unquote(Keyword.fetch!(opts, :name))
      @before_compile KitsulanWeb.Connect.Service
    end
  end

  defmacro rpc(method, request, response, opts \\ []) when is_binary(method) do
    function = method |> Macro.underscore() |> String.to_atom()

    quote do
      @connect_rpcs %{
        method: unquote(method),
        function: unquote(function),
        request: unquote(request),
        response: unquote(response),
        auth: Keyword.get(unquote(opts), :auth, :required),
        idempotency_key: Keyword.get(unquote(opts), :idempotency_key, false),
        limit:
          Keyword.get(
            unquote(opts),
            :limit,
            KitsulanWeb.Connect.Service.default_limit(unquote(method), unquote(opts))
          )
      }
    end
  end

  @doc false
  def default_limit(method, opts) do
    cond do
      Keyword.get(opts, :auth) == :none -> :none
      String.starts_with?(method, ["Get", "List", "Search"]) -> :none
      true -> :changes
    end
  end

  defmacro __before_compile__(env) do
    clauses =
      for rpc <- Module.get_attribute(env.module, :connect_rpcs) do
        quote do
          def __connect_rpc__(unquote(rpc.method)), do: {:ok, unquote(Macro.escape(rpc))}
        end
      end

    quote do
      @doc false
      def __connect_service__, do: @connect_service

      @doc false
      unquote_splicing(clauses)
      def __connect_rpc__(_method), do: :error
    end
  end
end
