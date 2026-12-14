defmodule PluteusWeb.Router do
  use PluteusWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PluteusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers

    # A rendered surface may answer with no principal (the design language and §4.4's
    # question). Identity is attached where the proxy named one. Contexts follows it:
    # spec-10 §14.5's preferences are read per principal.
    plug PluteusWeb.Identify
    plug PluteusWeb.Contexts
    plug PluteusWeb.Surface
  end

  # spec-07 §4.1: an entity URI answers with the interface where `Accept` contains
  # `text/html`, and with the representation otherwise, at the same URI under the same
  # authorization. `Negotiate` decides which before the session is read.
  pipeline :api do
    plug :accepts, ["json", "html"]
    plug PluteusWeb.Negotiate
    plug :fetch_session
    plug PluteusWeb.ForwardAuth
    plug PluteusWeb.Surface
  end

  # Every surface in spec-10 §9 is the requesting principal's, so identity is required
  # (§9.2, §14.1). `ForwardAuth` refuses a request carrying no principal. The `:browser`
  # pipeline's `Identify` does not.
  #
  # Unlike `:api`, this answers only HTML. A browse mode is not a res and has no
  # representation.
  pipeline :interface do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PluteusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug PluteusWeb.ForwardAuth
    plug PluteusWeb.Contexts
    plug PluteusWeb.Surface
    plug PluteusWeb.Declared

    # Runs after `Declared`, so a request redirected to declare a surface does not enrol a
    # device.
    plug PluteusWeb.Device
  end

  # An entity URI, which answers both things §10.1 names. `Representation` answers the
  # representation and halts; what survives is a request for the interface.
  pipeline :entity do
    plug :accepts, ["json", "html"]
    plug PluteusWeb.Negotiate
    plug :fetch_session
    plug PluteusWeb.ForwardAuth
    plug PluteusWeb.Surface
    plug PluteusWeb.Representation

    plug :fetch_live_flash
    plug :put_root_layout, html: {PluteusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug PluteusWeb.Contexts
    plug PluteusWeb.Declared
    plug PluteusWeb.Device
  end

  # The one surface exempt from forward authentication (spec-07 §3.2). An app password
  # authenticates the request. The request must still come through the proxy.
  pipeline :subsonic do
    plug PluteusWeb.Subsonic.CrossOrigin
    plug PluteusWeb.Subsonic.Authenticate
  end

  pipeline :onboarding do
    plug :accepts, ["json"]
    plug PluteusWeb.ForwardAuth, require_principal: false
  end

  scope "/", PluteusWeb do
    pipe_through :browser

    # The design language, rendered. It is not at `/`, the catalogue's address.
    get "/design", PageController, :home

    # Surface declaration (spec-10 §4.4). A surface is not a res and has a path of its own
    # (§10.1).
    get "/surface", SurfaceController, :ask
    post "/surface", SurfaceController, :declare
  end

  scope "/", PluteusWeb do
    pipe_through :onboarding

    post "/onboarding", OnboardingController, :create
  end

  # §9.2's modes. One LiveView answers every mode, with the mode as its `live_action`.
  # Only a mode with an address has a route. The chrome renders a mode with no address
  # disabled, with the reason (§17.3).
  #
  # The live session carries the shape `PluteusWeb.Interface` owns. The identity hook is
  # declared by `PluteusWeb.surface/0`.
  #
  # Every interface surface is in this one session, so moving between them is a live
  # navigation, not a page load.
  live_session :interface, session: {PluteusWeb.Interface, :session, []} do
    scope "/", PluteusWeb do
      pipe_through :interface

      # §9.2's modes. One LiveView serves them all. The segment is the registry's name for
      # the mode.
      for {mode, at} <- PluteusWeb.Chrome.addressed(),
          PluteusWeb.Native.collection_at(String.split(at, "/", trim: true)) == nil do
        live at, BrowseLive, :"#{mode}"
      end

      # §9.5's search, a surface over the same selection. In this live session, reaching it
      # is a navigation.
      live "/search", BrowseLive, :search

      # Annex A.8.1 places part of the vendored glyph licence obligation in the interface,
      # and spec-05 §6.4 may require a corpus's credit be shown where its data is used.
      live "/notices", NoticesLive, :index

      # What a principal signs apps in with (spec-07 §3.2).
      live "/account", AccountLive, :index

      # §12.1's primary surfaces, addressed beneath the work (§10.1). The segments come from
      # the registry.
      for surface <- PluteusWeb.Native.surfaces() do
        live "/works/:id/#{surface}", SurfaceLive, :"#{surface}"
      end
    end

    # Entity URIs for the kinds that answer an interface (§9.1). The pipeline halts
    # representation requests, so these routes receive page requests. The kind is fixed by
    # the path.
    scope "/", PluteusWeb do
      pipe_through :entity

      for {kind, path} <- PluteusWeb.Native.paths(), PluteusWeb.Native.negotiates?(kind) do
        live "/#{path}/:id", EntityLive, :show
      end

      # The findings surface (§16.1). The pipeline answers its resource form (spec-07 §4.1)
      # before this route.
      live "/findings", FindingsLive, :index

      # A mode at a kind's collection address: §9.2's Places at `/places`. The pipeline
      # answers the collection's representation; the mode is the interface.
      for {mode, at} <- PluteusWeb.Chrome.addressed(),
          PluteusWeb.Native.collection_at(String.split(at, "/", trim: true)) != nil do
        live at, BrowseLive, :"#{mode}"
      end
    end
  end

  # Entity URIs (§9.1). The kind is fixed by the path; an identifier of another kind is not
  # found.
  scope "/", PluteusWeb do
    pipe_through :api

    for {kind, path} <- PluteusWeb.Native.paths() do
      # A collection a mode shares its address with is answered by the entity pipeline,
      # ahead of the mode's own route.
      unless "/#{path}" in Enum.map(PluteusWeb.Chrome.addressed(), &elem(&1, 1)) do
        get "/#{path}", EntityController, :index, assigns: %{kind: kind}
      end

      # A kind that answers an interface has its address above: the pipeline answers the
      # representation and the route the page. Other kinds keep their own route.
      unless PluteusWeb.Native.negotiates?(kind) do
        get "/#{path}/:id", EntityController, :show, assigns: %{kind: kind}
      end

      delete "/#{path}/:id", EntityController, :delete, assigns: %{kind: kind}
      post "/#{path}/:id/categories", WriteController, :categorize, assigns: %{kind: kind}

      # Attributes apply to works and expressions (spec-01 §6.5).
      if kind in [:work, :expression] do
        post "/#{path}/:id/attributes", WriteController, :revise_attributes,
          assigns: %{kind: kind}
      end

      # Presentation assets (spec-10 §11.1). The kind is fixed by the path (§9.1).
      get "/#{path}/:id/presentation/:profile", PresentationController, :show,
        assigns: %{kind: kind}

      # One page of a container of pages (§12.1). The page is a segment: one address per
      # page.
      get "/#{path}/:id/presentation/:profile/:page", PresentationController, :show,
        assigns: %{kind: kind}

      # Tiled pyramid under the IIIF Image API grammar (§11.2). The grammar's segments are
      # the route.
      get "/#{path}/:id/iiif/info.json", IiifController, :information, assigns: %{kind: kind}

      get "/#{path}/:id/iiif/:region/:size/:rotation/:quality", IiifController, :tile,
        assigns: %{kind: kind}
    end

    get "/assets/:id/content", ContentController, :show

    post "/nomens", WriteController, :create_nomen
    post "/annotations", WriteController, :annotate
    post "/duplicate-candidates", WriteController, :propose
    post "/duplicate-candidates/:id/decision", WriteController, :decide
    post "/recyclings/:id/restoration", WriteController, :restore
    delete "/recyclings/:id", WriteController, :empty

    get "/changes", ChangeController, :index

    # Platform class (§11.2). The consumption class has no route (§11.3); each principal
    # reaches it through its own surfaces.
    get "/platform-events", PlatformEventController, :index

    # The index is a resource and §16.1's surface, sharing its address with the pipeline's
    # representation. A finding is a resource only, with its own route.
    get "/findings/:id", FindingController, :show
    post "/findings/:id/clearing", WriteController, :clear_finding

    get "/devices", DeviceController, :index
    post "/devices", DeviceController, :create
    delete "/devices/:id", DeviceController, :delete

    # Preferences (spec-10 §14.5) are the requesting principal's. The path carries no
    # principal (spec-07 §4.5).
    get "/preferences", PreferenceController, :index
    put "/preferences", PreferenceController, :update
  end

  scope "/rest", PluteusWeb do
    pipe_through :subsonic

    get "/:endpoint", SubsonicController, :dispatch
    post "/:endpoint", SubsonicController, :dispatch

    # A browser's question before a cross-origin request, which the pipeline answers.
    options "/:endpoint", SubsonicController, :dispatch
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:pluteus, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: PluteusWeb.Telemetry
    end
  end
end
