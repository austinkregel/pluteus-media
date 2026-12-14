# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

# Three databases, and every ecto task walks this list. The queue's is separate because
# Oban polls whether or not anything is happening, and on one server that work shares a
# connection pool, shared buffers and autovacuum with the request a person is waiting on.
# The corpora's is separate because they are large and imported in bulk.
config :pluteus,
  ecto_repos: [Pluteus.Repo, Pluteus.Jobs.Repo, Pluteus.Corpus.Repo],
  generators: [timestamp_type: :utc_datetime, binary_id: true]

# Where each repo's migrations are, in every environment. `mix ecto.migrate` reads it
# here; left unset it defaults to `priv/` plus the module's last segment, which is `repo`,
# so the database would be handed the catalogue's migrations and would take them.
config :pluteus, Pluteus.Jobs.Repo, priv: "priv/jobs_repo"
config :pluteus, Pluteus.Corpus.Repo, priv: "priv/corpus_repo"

# The catalogue's queries are a page's, answered while a person waits, and Postgres
# compiles a plan whose estimated cost passes its threshold before running it. The
# recursive queries over what holds what are estimated at hundreds of times the rows they
# return, so they cross it every time, and compiling took half a second or more of an
# artist page's queries that run in a third of that without. Compiling changes no answer.
#
# The types are Postgres's own and pgvector's, which spec-09 §10.2's vectors are held as.
config :pluteus, Pluteus.Repo, parameters: [jit: "off"], types: Pluteus.PostgresTypes

# Background work. Concurrency is set here and nowhere else: a worker never
# spawns its own pool. Verification reads whole files, so two at a time keeps
# the disks from thrashing while a pass over a large library still progresses.
# spec-07 §5.1: how often the change feed's release is advanced. A push to
# sockets follows each advance, so this is also how long a change can wait
# before a device hears of it.
config :pluteus, Pluteus.Changes.Release, start: true, interval: 1_000

# Off by default. A release replaces `priv` rather than editing it underneath a running
# node, and there is no `assets/` there to write a stylesheet into.
config :pluteus, Pluteus.Design.Watcher, start: false

config :pluteus, Oban,
  engine: Oban.Engines.Basic,
  repo: Pluteus.Jobs.Repo,
  # Two derivatives at a time: generating one reads a whole master and writes a new
  # file, so the bound here is the disks' rather than the scheduler's.
  # One corpus at a time: an import is a bulk load into one database, and two at once
  # would contend for its disk and gain nothing.
  # spec-05 §7: each matching stage's concurrency is set here and nowhere beneath it. One
  # at a time, so a place or a source's agent is made once however many photographs were
  # taken there.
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
  # Finished jobs are kept a week for inspection, then pruned. Nothing is known
  # only to a job: a failure a person must act on is a finding.
  pruner: [max_age: {7, :days}],
  # A node that stops while a job is running leaves that job executing for ever, and the
  # schedule below inserts at most one of each worker at a time — so one interrupted job
  # stops its whole stage, silently and permanently. Every restart of this deployment has
  # been leaving them: acquisition stopped dead for an hour after one, and analysis had
  # jobs stranded for three weeks.
  #
  # Half an hour, which is longer than any stage here takes on one item — the longest is
  # re-encoding a film — so a job this rescues is one nothing is working on.
  lifeline: [rescue_after: {30, :minutes}],
  cron: [
    crontab: [
      # spec-04 §3: each stage is scheduled work finding its own due items.
      {"* * * * *", Pluteus.Workers.AcquireFromInbox},
      # spec-04 §4.8: the library roots, walked less often than the inbox, since a walk
      # stats every file a share holds.
      {"*/10 * * * *", Pluteus.Workers.AdoptFromLibrary},
      {"* * * * *", Pluteus.Workers.IdentifyAcquisitions},
      {"* * * * *", Pluteus.Workers.PlaceAcquisitions},
      {"* * * * *", Pluteus.Workers.NormalizeHoldings},
      {"*/5 * * * *", Pluteus.Workers.ScheduleAnalysis},
      # spec-09 §10.2: the index follows what has been measured, and a pass that finds
      # nothing new measured writes nothing.
      {"8-59/10 * * * *", Pluteus.Workers.IndexSound},
      {"*/10 * * * *", Pluteus.Workers.ResolveCredits},
      {"30 4 * * *", Pluteus.Workers.FindStrayBytes},
      # spec-03 §5.2: verification is scheduled, not incidental.
      {"0 * * * *", Pluteus.Workers.ScheduleVerification},
      # spec-04 §5.4: each recording is played through once, and one that stops before it
      # says it does is a finding. A pass runs for minutes and no second one is queued
      # beside it, so the minute after it ends is when the next begins.
      {"* * * * *", Pluteus.Workers.PlayRecordings},
      # [spec-10] §11.6: the derivative cache is bounded, and the bound is kept by a
      # pass that records having run.
      {"20 * * * *", Pluteus.Workers.EvictPresentationAssets},
      # spec-01 §14.1: the recycle-bin window closes on its own.
      {"0 3 * * *", Pluteus.Workers.PurgeExpired},
      # spec-03 §8.3: what may be held twice, and agents of one name, are raised as pairs
      # for a person to decide.
      {"40 * * * *", Pluteus.Workers.DetectDuplicates},
      # spec-05 §5.7: a fetched corpus is fetched on a schedule. Daily, after GeoNames
      # regenerates its dump at about 02:50 UTC; the worker asks the publisher nothing on
      # a day the corpus is not due.
      {"0 5 * * *", Pluteus.Workers.AcquireCorpus, args: %{corpus: "geonames"}},
      # MusicBrainz begins an export at about 00:20 UTC on Wednesdays and Saturdays and
      # finishes its archives by about 05:15.
      {"0 7 * * *", Pluteus.Workers.AcquireCorpus, args: %{corpus: "musicbrainz"}},
      # Open Library dumps monthly; the October 2026 dump's files were last modified two
      # days after the date it is named for, and the worker asks nothing until one is due.
      {"0 9 * * *", Pluteus.Workers.AcquireCorpus, args: %{corpus: "open_library"}},
      # IMDb regenerates its datasets daily, the November 2026 files last modified at
      # about 00:30–00:50 UTC, and not together; a day the two state different runs is
      # one the worker begins nothing on and tries again.
      {"0 2 * * *", Pluteus.Workers.AcquireCorpus, args: %{corpus: "imdb"}},
      # spec-05 §7: matching runs on a schedule over the catalog, never because of a render
      # or a search (§14).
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

# spec-04 §4.1. A file is acquired once its size and modification time have
# held for the settle interval; a minute outlasts the pauses of a slow network
# copy without leaving a finished file waiting long.
#
# spec-03 §3.2: each asset is verified at the interval configured for its
# broad class.
#
# spec-04 §5.4: playing a recording through reads all of it. A pass stops starting new ones
# after its budget, as adoption does, and the next pass carries on.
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

# spec-04 §4.7. The directories the household keeps media in, catalogued where they
# lie and never written to. Each is a name, the path it is mounted at read-only, and
# the verification interval its assets take. None unless a deployment names some.
#
# Adopting a file reads every byte of it over a share, and a library of terabytes takes
# days to read once. A pass stops starting new adoptions after the budget, so no job
# outlives the queue's rescue window, and the next pass carries on where it left off.
config :pluteus, Pluteus.Library, roots: [], adopt_budget_seconds: 600

# [spec-10] §11.6. The derivative cache's bound, which is capacity rather than
# vocabulary and so is configured here and not in §20's registry. Age and size both
# bound it: a library browsed daily never idles out, and one browsed once never
# reaches the ceiling. The period is what a run is called overdue against.
config :pluteus, Pluteus.Presentation,
  byte_ceiling: 5 * 1024 * 1024 * 1024,
  idle_seconds: 30 * 86_400,
  eviction_period_seconds: 3_600

# spec-04 §8. The deriving tools that run, and the wire schema versions a tool
# response may carry.
#
# spec-09 §10.1. For each type of body more than one tool produces, the tools in the order
# a query prefers them.
config :pluteus, Pluteus.Analysis,
  tools: [Pluteus.Analysis.Native, Pluteus.Analysis.Sidecar],
  schema_versions: [1],
  preferred: %{"measurements" => ["pluteus-native", "pluteus-sidecar"]}

# Beat tracking and constant-Q analysis of a long recording take a while; the
# timeout bounds one request, and a timeout is a transient failure.
config :pluteus, Pluteus.Analysis.Sidecar, url: "http://sidecar:8000", timeout_ms: 600_000

# spec-04 §6.4. Credits are resolved against MusicBrainz only with a contact
# for its User-Agent, which MusicBrainz requires. There is no default: a deployment
# sets one, or makes no request.
config :pluteus, Pluteus.Ingest.MusicBrainz, contact: nil

# Identity arrives from a reverse proxy running forward auth. The subject is
# the email address the provider sends, which is not stable across an email
# change; spec-06 §3.2 records the consequence. Header names are lowercase, as
# Plug holds them.
config :pluteus, PluteusWeb.ForwardAuth,
  subject_header: "x-authentik-email",
  secret_header: "x-pluteus-proxy-secret"

# Configure the endpoint
config :pluteus, PluteusWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: PluteusWeb.ErrorHTML, json: PluteusWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Pluteus.PubSub,
  live_view: [signing_salt: "Zu6C94T6"]

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  pluteus: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  pluteus: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# spec-07 §8. An app password, or a token made from one, travels in the query string,
# where the Subsonic protocol puts it; it is kept out of the application's logs.
config :phoenix, :filter_parameters, ["password", "apiKey", "p", "t", "s"]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
