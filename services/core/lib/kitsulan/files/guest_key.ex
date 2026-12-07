defmodule Kitsulan.Files.GuestKey do
  @moduledoc """
  Ключ узла Kitsunebi для гостя (Р366): короткий ключ (`Kitsulan.Files.exchange_key/2`) на чтение
  всего `kitsulan:instance` — для адресов, которые ядро строит само: эмодзи и стикеры по id (Р292),
  значок и фон экрана входа, картинки сообщества по приглашению (Р289, Р291). Один ключ на час
  вместо паспорта на каждый файл: адрес короче, а переадресация одинакова и кешируется браузером.

  Ключ меняется, когда до срока меньше 20 минут: переадресацию браузер помнит 10 минут. Узел не дал
  ключ (недоступен или до Р366) — минуту адреса строятся с паспортом, потом попытка снова. Ключ —
  на адрес узла: адрес сменили — ключ новый.
  """

  use GenServer

  alias Kitsulan.Files

  @namespace "kitsulan:instance"
  @ttl 3600
  @refresh_before 1200
  @retry_after 60

  def start_link(_opts), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  @doc "Ключ гостя и его срок (секунды) для узла `base`; `:error` — строить адрес с паспортом."
  @spec get(String.t()) :: {:ok, String.t(), integer()} | :error
  def get(base), do: GenServer.call(__MODULE__, {:get, base}, 15_000)

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({:get, base}, _from, state) do
    now = System.system_time(:second)

    case state[base] do
      {:key, key, exp} when exp - now > @refresh_before ->
        {:reply, {:ok, key, exp}, state}

      {:failed, until} when until > now ->
        {:reply, :error, state}

      _ ->
        claims = %{
          "sub" => "guest",
          "namespace" => @namespace,
          "action" => "cas:download",
          "resource" => "*",
          "iat" => now,
          "exp" => now + @ttl
        }

        case Files.exchange_key(@namespace, claims) do
          {:ok, key, exp} -> {:reply, {:ok, key, exp}, Map.put(state, base, {:key, key, exp})}
          :error -> {:reply, :error, Map.put(state, base, {:failed, now + @retry_after})}
        end
    end
  end
end
