defmodule KitsulanWeb.Router do
  use KitsulanWeb, :router

  # Служебное: жив ли инстанс и какая это сборка; готов ли он работать (Ш9б).
  scope "/", KitsulanWeb do
    get "/health", HealthController, :show
    get "/readyz", ReadyController, :show
  end

  # Шлюз сессии — WebSocket (docs/contracts/transport.md § 2).
  get "/gateway", KitsulanWeb.Gateway.Upgrade, []

  # Картинка своего эмодзи и стикера по id (Р292): переадресация на файл в Kitsunebi.
  get "/emojis/:file", KitsulanWeb.ExpressionImage, kind: :emoji
  get "/stickers/:file", KitsulanWeb.ExpressionImage, kind: :sticker

  # Вебхук LiveKit (Ш7): кто вошёл в голосовую комнату и кто вышел.
  post "/livekit/webhook", KitsulanWeb.LiveKitWebhook, []

  # Команды контракта — протокол Connect (docs/contracts/transport.md § 1).
  forward "/rpc", KitsulanWeb.Connect,
    services: [
      KitsulanWeb.Rpc.InstanceService,
      KitsulanWeb.Rpc.IdentityService,
      KitsulanWeb.Rpc.GuildService,
      KitsulanWeb.Rpc.MessageService,
      KitsulanWeb.Rpc.SettingsService,
      KitsulanWeb.Rpc.RelationshipService,
      KitsulanWeb.Rpc.DirectService,
      KitsulanWeb.Rpc.HomeService
    ]
end
