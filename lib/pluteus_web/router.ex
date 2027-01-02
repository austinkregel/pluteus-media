defmodule PluteusWeb.Router do
  use PluteusWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PluteusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers

    plug PluteusWeb.Authenticate
    plug PluteusWeb.Contexts
    plug PluteusWeb.Surface
  end

  pipeline :signed_out do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PluteusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug PluteusWeb.Contexts
    plug PluteusWeb.Surface
  end

  pipeline :administrators do
    plug PluteusWeb.Administrators
  end

  pipeline :api do
    plug :accepts, ["json", "html"]
    plug PluteusWeb.Negotiate
    plug :fetch_session
    plug PluteusWeb.AuthenticateClient
    plug :protect_from_forgery
    plug PluteusWeb.Surface
  end

  pipeline :interface do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PluteusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug PluteusWeb.Authenticate
    plug PluteusWeb.Contexts
    plug PluteusWeb.Surface
    plug PluteusWeb.Declared

    plug PluteusWeb.Device
  end

  pipeline :entity do
    plug :accepts, ["json", "html"]
    plug PluteusWeb.Negotiate
    plug :fetch_session
    plug PluteusWeb.AuthenticateClient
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

  pipeline :subsonic do
    plug PluteusWeb.Subsonic.CrossOrigin
    plug PluteusWeb.Subsonic.Authenticate
  end

  pipeline :storage_service do
    plug :accepts, ["json"]
  end

  scope "/auth", PluteusWeb do
    pipe_through :signed_out

    get "/sign-in", SignInController, :new
    get "/callback", SignInController, :callback
    post "/sign-out", SignInController, :delete
    get "/signed-out", SignInController, :signed_out
  end

  scope "/", PluteusWeb do
    pipe_through :browser

    get "/", PageController, :index
    get "/design", PageController, :home

    get "/surface", SurfaceController, :ask
    post "/surface", SurfaceController, :declare

    get "/onboarding", OnboardingController, :new
    post "/onboarding", OnboardingController, :create
  end

  live_session :interface, session: {PluteusWeb.Interface, :session, []} do
    scope "/", PluteusWeb do
      pipe_through :interface

      for {mode, at} <- PluteusWeb.Chrome.addressed(),
          PluteusWeb.Native.collection_at(String.split(at, "/", trim: true)) == nil do
        live at, BrowseLive, :"#{mode}"
      end

      live "/search", BrowseLive, :search

      live "/findings/set-aside", FindingsLive, :set_aside
      live "/findings/cleared", FindingsLive, :cleared
      live "/findings/kinds/:kind", FindingKindLive, :show
      live "/findings/recordings", FindingRecordingsLive, :index
      live "/findings/copies/:key", FindingCopiesLive, :show
      live "/findings/pairs/:id", FindingPairLive, :show

      live "/notices", NoticesLive, :index

      live "/account", AccountLive, :index

      for surface <- PluteusWeb.Native.surfaces() do
        live "/works/:id/#{surface}", SurfaceLive, :"#{surface}"
      end
    end

    scope "/", PluteusWeb do
      pipe_through :entity

      for {kind, path} <- PluteusWeb.Native.paths(), PluteusWeb.Native.negotiates?(kind) do
        live "/#{path}/:id", EntityLive, :show
      end

      live "/findings", FindingsLive, :index

      for {mode, at} <- PluteusWeb.Chrome.addressed(),
          PluteusWeb.Native.collection_at(String.split(at, "/", trim: true)) != nil do
        live at, BrowseLive, :"#{mode}"
      end
    end
  end

  live_session :administration, session: {PluteusWeb.Interface, :session, []} do
    scope "/", PluteusWeb do
      pipe_through [:interface, :administrators]

      live "/settings", SettingsLive, :index
      live "/settings/jobs/:name", SettingsLive, :job
      live "/settings/performance", PerformanceLive, :overview
      live "/settings/performance/work", PerformanceLive, :work
      live "/settings/performance/query/:id", PerformanceLive, :query
    end
  end

  scope "/", PluteusWeb do
    pipe_through :api

    for {kind, path} <- PluteusWeb.Native.paths() do
      unless "/#{path}" in Enum.map(PluteusWeb.Chrome.addressed(), &elem(&1, 1)) do
        get "/#{path}", EntityController, :index, assigns: %{kind: kind}
      end

      unless PluteusWeb.Native.negotiates?(kind) do
        get "/#{path}/:id", EntityController, :show, assigns: %{kind: kind}
      end

      delete "/#{path}/:id", EntityController, :delete, assigns: %{kind: kind}
      post "/#{path}/:id/categories", WriteController, :categorize, assigns: %{kind: kind}

      if kind in [:work, :expression] do
        post "/#{path}/:id/attributes", WriteController, :revise_attributes,
          assigns: %{kind: kind}
      end

      get "/#{path}/:id/presentation/:profile", PresentationController, :show,
        assigns: %{kind: kind}

      get "/#{path}/:id/presentation/:profile/:page", PresentationController, :show,
        assigns: %{kind: kind}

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

    get "/platform-events", PlatformEventController, :index

    get "/findings/:id", FindingController, :show
    get "/findings/:id/picture", FindingController, :picture
    post "/findings/:id/clearing", WriteController, :clear_finding

    get "/devices", DeviceController, :index
    post "/devices", DeviceController, :create
    delete "/devices/:id", DeviceController, :delete

    get "/preferences", PreferenceController, :index
    put "/preferences", PreferenceController, :update
  end

  scope "/rest", PluteusWeb do
    pipe_through :subsonic

    get "/:endpoint", SubsonicController, :dispatch
    post "/:endpoint", SubsonicController, :dispatch

    options "/:endpoint", SubsonicController, :dispatch
  end

  scope "/storage-service", PluteusWeb do
    pipe_through :storage_service

    put "/", StorageServiceController, :join
    post "/claims", StorageServiceController, :claim
    post "/leases", StorageServiceController, :extend
    put "/leases/:lease/parts/:offset", StorageServiceController, :part
    post "/leases/:lease/report", StorageServiceController, :report
  end

  if Application.compile_env(:pluteus, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through [:browser, :administrators]

      live_dashboard "/dashboard", metrics: PluteusWeb.Telemetry
    end
  end
end
