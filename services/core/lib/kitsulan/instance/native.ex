defmodule Kitsulan.Instance.Native do
  @moduledoc """
  NIF ключа инстанса (Р366): ML-DSA-44 крейта `libcrux-ml-dsa` — постквантовая половина
  составного ключа MLDSA44-Ed25519 (RFC 10073, `Kitsulan.Instance.Key`). OTP 29 подписывает
  ML-DSA только с пустым контекстом и не выводит открытый ключ из зерна, а RFC 10073 требует
  того и другого. Код — native/kitsulan_instance_nif; собирает Rustler при `mix compile`.
  """

  use Rustler, otp_app: :kitsulan, crate: "kitsulan_instance_nif"

  @doc "Ключи из зерна (32 байта): `{открытый 1312 Б, закрытый 2560 Б}`."
  @spec mldsa44_keypair(<<_::256>>) :: {:ok, {binary(), binary()}} | {:error, :badarg}
  def mldsa44_keypair(_seed), do: :erlang.nif_error(:nif_not_loaded)

  @doc """
  Подпись с контекстом (до 255 байт), 2420 байт; `randomness` — 32 случайных байта.
  `{:error, :rejected}` — подписать снова с другими случайными байтами.
  """
  @spec mldsa44_sign(binary(), binary(), binary(), <<_::256>>) ::
          {:ok, binary()} | {:error, :rejected | :badarg}
  def mldsa44_sign(_signing_key, _message, _context, _randomness),
    do: :erlang.nif_error(:nif_not_loaded)

  @doc "Проверка подписи с контекстом."
  @spec mldsa44_verify(binary(), binary(), binary(), binary()) :: boolean()
  def mldsa44_verify(_public_key, _message, _context, _signature),
    do: :erlang.nif_error(:nif_not_loaded)
end
