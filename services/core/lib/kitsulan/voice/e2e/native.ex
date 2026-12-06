defmodule Kitsulan.Voice.E2E.Native do
  @moduledoc """
  NIF журнала зашифрованного звонка (Ш7д, Р325): `ServerBlockchain` крейта `kitsulan-e2e`
  (clients/e2e) — блоки и рассылки сверки проверяются так же, как у клиентов. Код —
  native/kitsulan_e2e_nif; собирает Rustler при `mix compile` (нужен `cargo`).

  Журнал — ресурс NIF, изменяемый: держит его один процесс места голоса (`Kitsulan.Voice.E2E`).
  Блоки и рассылки участников — в локальном формате tde2e, наружу — в серверном.
  """

  use Rustler, otp_app: :kitsulan, crate: "kitsulan_e2e_nif"

  @typedoc "Журнал (ресурс NIF)."
  @type chain :: reference()

  @typedoc """
  Участник: `{user_id, флаги, открытый ключ, версия}`. С версии 2 (Р366) у участника ещё ключ
  ML-KEM-768 под подписью его ключа — его проверяет крейт, ядру он не нужен.
  """
  @type participant :: {integer(), integer(), binary(), integer()}

  @typedoc "Что делает блок: высота, ключ подписи, состав и права не-участников после него."
  @type info :: %{
          height: integer(),
          signer: binary(),
          participants: [participant()],
          external_permissions: integer()
        }

  @typedoc "`:stale` — блок не поверх последнего; `:invalid` — остальное."
  @type error :: {:error, {:stale | :invalid, String.t()}}

  @doc "Новый журнал; держит `keep_blocks` последних блоков."
  @spec new(pos_integer()) :: chain()
  def new(_keep_blocks), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Проверить блок без записи."
  @spec check_block(chain(), binary()) :: {:ok, info()} | error()
  def check_block(_chain, _block), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Записать блок: сведения и блок в серверном формате."
  @spec apply_block(chain(), binary()) :: {:ok, {info(), binary()}} | error()
  def apply_block(_chain, _block), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Рассылка сверки участника `user_id`: `{номер, рассылка в серверном формате}` или `nil` — для
  прошлого блока, уже не нужна.
  """
  @spec apply_broadcast(chain(), integer(), binary()) ::
          {:ok, {integer(), binary()} | nil} | error()
  def apply_broadcast(_chain, _user_id, _broadcast), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Блоки с высоты `from`: высота первого и блоки (серверный формат)."
  @spec blocks(chain(), integer()) :: {integer(), [binary()]}
  def blocks(_chain, _from), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Рассылки с номера `from`: номер первой и рассылки (серверный формат)."
  @spec broadcasts(chain(), integer()) :: {integer(), [binary()]}
  def broadcasts(_chain, _from), do: :erlang.nif_error(:nif_not_loaded)

  @doc "Высота последнего блока (-1 — пусто) и номер следующей рассылки."
  @spec heights(chain()) :: {integer(), integer()}
  def heights(_chain), do: :erlang.nif_error(:nif_not_loaded)

  # --- Участник звонка для тестов (native/kitsulan_e2e_nif/src/client.rs) ---
  #
  # Ядро ими не пользуется: тесты проверяют журнал насквозь, как его увидят клиенты. Случайность —
  # детерминированная, из зерна: это не настоящие ключи.

  @typedoc "Участник звонка для тестов (ресурс NIF)."
  @type client :: reference()

  @doc false
  def client_new(_user_id, _seed), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_new_classical(_user_id, _seed), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_join_block(_client, _last, _as_user), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_start(_client, _block), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_apply(_client, _block), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_remove_block(_client, _user_ids), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_outbound(_client), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_receive(_client, _message), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_emoji(_client), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_state(_client), do: :erlang.nif_error(:nif_not_loaded)
  @doc false
  def client_to_server(_bytes), do: :erlang.nif_error(:nif_not_loaded)
end
