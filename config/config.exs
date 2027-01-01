import Config

config :pluteus,
  ecto_repos: [Pluteus.Repo, Pluteus.Jobs.Repo, Pluteus.Corpus.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

config :pluteus, Pluteus.Jobs.Repo, priv: "priv/jobs_repo", stacktrace: true
config :pluteus, Pluteus.Corpus.Repo, priv: "priv/corpus_repo", stacktrace: true

config :pluteus, Pluteus.Repo,
  parameters: [jit: "off", max_parallel_workers_per_gather: "0"],
  types: Pluteus.PostgresTypes,
  stacktrace: true

config :phoenix, :stacktrace_depth, 20

config :pluteus, Pluteus.Changes.Release, start: true, interval: 1_000

config :pluteus, PluteusWeb.SettingsLive, reread_gap_ms: 1_000
config :pluteus, PluteusWeb.Findings.Reread, gap_ms: 1_000

config :pluteus, Pluteus.Design.Watcher, start: false

config :pluteus, Oban,
  engine: Oban.Engines.Basic,
  repo: Pluteus.Jobs.Repo,
  queues: [
    integrity: 2,
    lifecycle: 1,
    ingest: 1,
    analysis: 2,
    presentation: 2,
    corpora: 1,
    matching: 1,
    similarity: 1
  ],
  pruner: [max_age: {7, :days}],
  lifeline: false,
  cron: [
    crontab: [
      {"* * * * *", Pluteus.Workers.AcquireFromInbox},
      {"* * * * *", Pluteus.Workers.RescueOrphans},
      {"10 * * * *", Pluteus.Workers.AdoptFromLibrary},
      {"* * * * *", Pluteus.Workers.IdentifyAcquisitions},
      {"* * * * *", Pluteus.Workers.PlaceAcquisitions},
      {"* * * * *", Pluteus.Workers.SayKinds},
      {"* * * * *", Pluteus.Workers.NormalizeHoldings},
      {"*/5 * * * *", Pluteus.Workers.ScheduleAnalysis},
      {"8-59/10 * * * *", Pluteus.Workers.IndexSound},
      {"*/10 * * * *", Pluteus.Workers.ResolveCredits},
      {"30 4 * * *", Pluteus.Workers.FindStrayBytes},
      {"*/10 * * * *", Pluteus.Workers.ScheduleVerification},
      {"* * * * *", Pluteus.Workers.PlayRecordings},
      {"20 * * * *", Pluteus.Workers.EvictPresentationAssets},
      {"0 3 * * *", Pluteus.Workers.PurgeExpired},
      {"40 * * * *", Pluteus.Workers.DetectDuplicates},
      {"0 5 * * *", Pluteus.Workers.AcquireCorpus, args: %{corpus: "geonames"}},
      {"0 7 * * *", Pluteus.Workers.AcquireCorpus, args: %{corpus: "musicbrainz"}},
      {"0 9 * * *", Pluteus.Workers.AcquireCorpus, args: %{corpus: "open_library"}},
      {"0 2 * * *", Pluteus.Workers.AcquireCorpus, args: %{corpus: "imdb"}},
      {"*/5 * * * *", Pluteus.Workers.KeyPositions},
      {"1-59/5 * * * *", Pluteus.Workers.ResolvePositions},
      {"2-59/5 * * * *", Pluteus.Workers.ApplyPositions},
      {"3-59/5 * * * *", Pluteus.Workers.KeyMusic},
      {"4-59/5 * * * *", Pluteus.Workers.ResolveMusic},
      {"*/5 * * * *", Pluteus.Workers.ApplyMusic},
      {"1-59/5 * * * *", Pluteus.Workers.KeyBooks},
      {"2-59/5 * * * *", Pluteus.Workers.ResolveBooks},
      {"3-59/5 * * * *", Pluteus.Workers.ApplyBooks},
      {"2-59/5 * * * *", Pluteus.Workers.KeyTelevision},
      {"3-59/5 * * * *", Pluteus.Workers.ResolveTelevision},
      {"4-59/5 * * * *", Pluteus.Workers.ApplyTelevision}
    ]
  ]

config :pluteus, Pluteus.Jobs.Presence, start: true

config :pluteus, Pluteus.Ingest,
  settle_seconds: 60,
  play_budget_seconds: 600,
  verification_interval_seconds: %{
    audio: 90 * 86_400,
    video: 90 * 86_400,
    image: 90 * 86_400,
    text: 90 * 86_400,
    package: 90 * 86_400,
    software: 90 * 86_400,
    companion: 90 * 86_400
  }

config :pluteus, Pluteus.Ingest.SayKind, round_seconds: 10, at_once: 25

config :pluteus, Pluteus.Library, roots: [], adopt_budget_seconds: 240

config :pluteus, Pluteus.Library.Adopt, at_once: 16

config :pluteus, Pluteus.Assets, library_corruption_checks: false

config :pluteus, Pluteus.Library.ReadingHours,
  from: ~T[01:00:00],
  until: ~T[05:00:00],
  verification_bytes: 80 * 1024 * 1024 * 1024

config :pluteus, Pluteus.StorageServices, arrivals_bytes: 20 * 1024 * 1024 * 1024

config :pluteus, Pluteus.Presentation,
  byte_ceiling: 5 * 1024 * 1024 * 1024,
  idle_seconds: 30 * 86_400,
  eviction_period_seconds: 3_600

config :pluteus, Pluteus.Analysis,
  analysers: [Pluteus.Analysis.Sidecar],
  schema_versions: [2],
  preferred: %{"measurements" => ["pluteus-native", "pluteus-sidecar"]}

config :pluteus, Pluteus.Analysis.Sidecar, url: "http://sidecar:8000", timeout_ms: 3_600_000

config :pluteus, Pluteus.Ingest.MusicBrainz, contact: nil

config :pluteus, Pluteus.Oidc, session_seconds: 24 * 3_600

config :pluteus, secure_cookies: false

config :pluteus, PluteusWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: PluteusWeb.ErrorHTML, json: PluteusWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Pluteus.PubSub,
  live_view: [signing_salt: "Zu6C94T6"]

config :esbuild,
  version: "0.25.4",
  pluteus: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

config :tailwind,
  version: "4.1.12",
  pluteus: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

config :phoenix, :filter_parameters, ["password", "apiKey", "code", "p", "t", "s"]

config :phoenix, :json_library, Jason

import_config "#{config_env()}.exs"
