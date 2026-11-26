defmodule Kitsulan.OfflineAction do
  @moduledoc """
  Время офлайн-действия (Р23, docs/contracts/transport.md § 1.3). Клиент
  присылает `issued_at_ms` — когда пользователь нажал, по часам устройства,
  поправленным на смещение до сервера. Ядро ему доверяет, но не дальше
  своих часов: действие не может случиться в будущем, а иначе устройство с
  убежавшими часами перебивало бы правки, сделанные позже.
  """

  @doc "0 или меньше — сейчас; позже времени сервера — сейчас; иначе как есть."
  @spec issued_at(integer()) :: integer()
  def issued_at(issued_at_ms) do
    now = System.os_time(:millisecond)
    if issued_at_ms <= 0, do: now, else: min(issued_at_ms, now)
  end
end
