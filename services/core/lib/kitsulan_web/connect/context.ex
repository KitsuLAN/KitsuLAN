defmodule KitsulanWeb.Connect.Context do
  @moduledoc """
  Контекст вызова Connect: кто вызывает и откуда. `user` и `device` пусты у
  вызовов без сессии (`auth: :none`).
  """

  @type t :: %__MODULE__{
          user: Kitsulan.Identity.User.t() | nil,
          device: Kitsulan.Identity.Device.t() | nil,
          remote_ip: String.t()
        }

  defstruct user: nil, device: nil, remote_ip: ""
end
