defmodule PluteusWeb do
  @moduledoc "The entrypoint for defining the web interface: controllers, components and channels."

  def static_paths, do: ~w(assets fonts images favicon.ico robots.txt)

  def router do
    quote do
      use Phoenix.Router, helpers: false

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

  def live_view do
    quote do
      use Phoenix.LiveView

      unquote(html_helpers())
    end
  end

  @doc "A LiveView a request reaches directly, with the identity and search hooks every surface uses."
  def surface do
    quote do
      use PluteusWeb, :live_view

      on_mount PluteusWeb.Live.Identity
      on_mount PluteusWeb.Live.Search
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      import Phoenix.HTML
      import PluteusWeb.CoreComponents
      import PluteusWeb.Icon

      alias Phoenix.LiveView.JS
      alias PluteusWeb.Layouts

      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: PluteusWeb.Endpoint,
        router: PluteusWeb.Router,
        statics: PluteusWeb.static_paths()
    end
  end

  @doc "Dispatches `use PluteusWeb, which` to the matching quoted definition."
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
