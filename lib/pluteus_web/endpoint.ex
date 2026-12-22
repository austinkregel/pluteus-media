defmodule PluteusWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :pluteus

  alias Pluteus.Design.Faces

  @session_options [
    store: :cookie,
    key: "_pluteus_key",
    signing_salt: "+frTnZP5",
    same_site: "Lax"
  ]

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:x_headers, session: @session_options]],
    longpoll: [connect_info: [:x_headers, session: @session_options]]

  socket "/socket", PluteusWeb.ClientSocket,
    websocket: [connect_info: [:x_headers]],
    longpoll: false

  plug Plug.Static,
    at: "/fonts",
    from: {:pluteus, "priv/fonts"},
    gzip: false,
    only: Faces.files()

  plug Plug.Static,
    at: "/",
    from: :pluteus,
    gzip: not code_reloading?,
    only: PluteusWeb.static_paths(),
    raise_on_missing_only: code_reloading?

  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :pluteus
  end

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    body_reader: {PluteusWeb.RawFormBody, :read_body, []},
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug PluteusWeb.Router
end
