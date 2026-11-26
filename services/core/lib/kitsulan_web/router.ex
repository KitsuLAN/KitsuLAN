defmodule KitsulanWeb.Router do
  use KitsulanWeb, :router

  # Служебное: жив ли инстанс и какая это сборка.
  scope "/", KitsulanWeb do
    get "/health", HealthController, :show
  end

  # Команды контракта — протокол Connect (docs/contracts/transport.md § 1).
  forward "/rpc", KitsulanWeb.Connect,
    services: [
      KitsulanWeb.Rpc.InstanceService,
      KitsulanWeb.Rpc.IdentityService,
      KitsulanWeb.Rpc.GuildService,
      KitsulanWeb.Rpc.MessageService
    ]
end
