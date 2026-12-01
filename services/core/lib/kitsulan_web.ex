defmodule KitsulanWeb do
  @moduledoc """
  The entrypoint for defining your web interface, such
  as controllers, components, channels, and so on.

  This can be used in your application as:

      use KitsulanWeb, :controller
      use KitsulanWeb, :html

  The definitions below will be executed for every controller,
  component, etc, so keep them short and clean, focused
  on imports, uses and aliases.

  Do NOT define functions inside the quoted expressions
  below. Instead, define additional modules and import
  those modules here.
  """

  def static_paths, do: ~w(assets fonts images favicon.ico robots.txt)

  def router do
    quote do
      use Phoenix.Router, helpers: false

      # Import common connection and controller functions to use in pipelines
      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:html, :json]

      import Plug.Conn

      unquote(verified_routes())
    end
  end

  @doc "Страница LiveView панели администратора (Р298)."
  def admin_live do
    quote do
      use Phoenix.LiveView

      import KitsulanWeb.Admin.Components
      import KitsulanWeb.Admin.Text, only: [t: 1, t: 2]

      alias KitsulanWeb.Admin.Layouts

      unquote(verified_routes())
    end
  end

  @doc "Составные части страниц панели со своим состоянием — например, журнал страницами."
  def admin_live_component do
    quote do
      use Phoenix.LiveComponent

      import KitsulanWeb.Admin.Components
      import KitsulanWeb.Admin.Text, only: [t: 1, t: 2]

      unquote(verified_routes())
    end
  end

  @doc "Страницы панели администратора без LiveView — вход."
  def admin_html do
    quote do
      use Phoenix.Component

      import KitsulanWeb.Admin.Components
      import KitsulanWeb.Admin.Text, only: [t: 1, t: 2]

      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: KitsulanWeb.Endpoint,
        router: KitsulanWeb.Router,
        statics: KitsulanWeb.static_paths()
    end
  end

  @doc """
  When used, dispatch to the appropriate controller/live_view/etc.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
