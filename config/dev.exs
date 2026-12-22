import Config

config :pluteus, Pluteus.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "db",
  database: "pluteus_dev",
  stacktrace: true,
  show_sensitive_data_on_connection_error: false,
  pool_size: 10

config :pluteus, Pluteus.Jobs.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "jobs-db",
  database: "pluteus_dev_jobs",
  stacktrace: true,
  log: false,
  pool_size: 10

config :pluteus, Pluteus.Corpus.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "corpus-db",
  database: "pluteus_dev_corpora",
  stacktrace: true,
  log: false,
  pool_size: 10

config :pluteus, Pluteus.Corpus, directory: "/corpora"

config :pluteus, PluteusWeb.Endpoint,
  http: [ip: {0, 0, 0, 0}],
  url: [host: "localhost", port: 4101],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "fgKKwqnLc/1OngZhjg1JIh2PjKo5D1wl1NESFAexBSe8cetYaaGd3L2nwIoy/+TQ",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:pluteus, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:pluteus, ~w(--watch)]}
  ]

config :pluteus, PluteusWeb.Endpoint,
  live_reload: [
    web_console_logger: true,
    patterns: [
      ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
      ~r"lib/pluteus_web/router\.ex$"E,
      ~r"lib/pluteus_web/(controllers|live|components)/.*\.(ex|heex)$"E
    ]
  ]

config :pluteus, Pluteus.Storage, root: Path.expand("../storage", __DIR__)

config :pluteus, Pluteus.Ingest, inbox: Path.expand("../inbox", __DIR__)

config :pluteus, PluteusWeb.ForwardAuth,
  issuer: "http://localhost",
  secret: "development-proxy-secret"

config :pluteus, Pluteus.Principals.AppPassword,
  key: Base.decode64!("d1s3iR3lZ10xe2o34ZXVbRcMzUx46xhs5Or37knb2gE=")

config :pluteus, announce_onboarding: true

config :pluteus, Pluteus.Design.Watcher, start: true

config :pluteus, dev_routes: true

config :logger, :default_formatter, format: "[$level] $message\n"

config :phoenix, :stacktrace_depth, 20

config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  debug_heex_annotations: true,
  debug_attributes: true,
  enable_expensive_runtime_checks: true
