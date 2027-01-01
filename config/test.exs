import Config

config :pluteus, Pluteus.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "db",
  database: "pluteus_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 32,
  timeout: 120_000,
  queue_target: 5_000,
  queue_interval: 10_000

config :pluteus, Pluteus.Jobs.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "jobs-db",
  database: "pluteus_test_jobs#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 32,
  log: false,
  timeout: 120_000

config :pluteus, Pluteus.Corpus.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "corpus-db",
  database: "pluteus_test_corpora#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 32,
  log: false,
  timeout: 120_000

config :pluteus, Pluteus.Corpus, directory: Path.expand("../tmp/corpora/test", __DIR__)

config :pluteus, PluteusWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "tFUMUMAbmai5feQMvsNvsIqf4Mqvm77mvGgpG59V9D8TES9OgtfXVSpxhHhB/5fY",
  check_origin: false,
  server: false

config :logger, level: :warning

config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  enable_expensive_runtime_checks: true

config :phoenix,
  sort_verified_routes_query_params: true

config :pluteus, Pluteus.Storage, root: Path.expand("../tmp/storage/test", __DIR__)

config :pluteus, Pluteus.Presentation,
  byte_ceiling: 10_000,
  idle_seconds: 3_600,
  eviction_period_seconds: 3_600

config :pluteus, Pluteus.Ingest,
  settle_seconds: 60,
  verification_interval_seconds: %{
    audio: 90 * 86_400,
    video: 90 * 86_400,
    image: 90 * 86_400,
    text: 90 * 86_400,
    package: 90 * 86_400,
    software: 90 * 86_400,
    companion: 90 * 86_400
  },
  inbox: Path.expand("../tmp/inbox/test", __DIR__)

config :pluteus, Pluteus.Library,
  roots: [
    %{
      name: "library",
      path: Path.expand("../tmp/library/test", __DIR__),
      verification_interval_seconds: 180 * 86_400
    }
  ]

config :pluteus, Pluteus.Library.ReadingHours, from: ~T[00:00:00], until: ~T[00:00:00]

config :pluteus, Oban, testing: :manual

config :pluteus, Pluteus.Jobs.Presence, start: false

config :pluteus, PluteusWeb.SettingsLive, reread_gap_ms: 0
config :pluteus, PluteusWeb.Findings.Reread, gap_ms: 0

config :pluteus, Pluteus.Oidc,
  issuer: "https://auth.test",
  client: {:given, "pluteus", "test-client-secret"},
  key: nil

config :pluteus, announce_onboarding: false

config :pluteus, Pluteus.Changes.Release, start: false, interval: 20

config :pluteus, Pluteus.Principals.AppPassword,
  key: Base.decode64!("yEs9pQowv5KdjmIkJZScYR7ALjFoZ2cfExFbWKpVwvE=")
