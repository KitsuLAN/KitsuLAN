defmodule KitsulanWeb.Router do
  use KitsulanWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/api", KitsulanWeb do
    pipe_through :api
  end

  scope "/", KitsulanWeb do
    get "/health", HealthController, :show
  end
end
