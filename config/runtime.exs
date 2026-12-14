import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/pluteus start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :pluteus, PluteusWeb.Endpoint, server: true
end

config :pluteus, PluteusWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# The library roots (spec-04 §4.7), in development as in production. Optional: unset,
# a deployment keeps no library outside itself. Each root as name:path:days, separated
# by semicolons, where days is how often its files are verified:
#
#     LIBRARY_ROOTS="music:/library/music:180;shows:/library/shows:365"
#
# A test run configures roots of its own, so the variable is not read for one, even
# where the container it runs in states it.
with env when env != :test <- config_env(),
     stated when is_binary(stated) <- System.get_env("LIBRARY_ROOTS") do
  library_roots =
    for entry <- String.split(stated, ";", trim: true) do
      case String.split(entry, ":") do
        [name, path, days] ->
          %{
            name: name,
            path: path,
            verification_interval_seconds: String.to_integer(days) * 86_400
          }

        _malformed ->
          raise """
          environment variable LIBRARY_ROOTS has an entry that is not name:path:days.
          The entry was #{inspect(entry)}.
          """
      end
    end

  config :pluteus, Pluteus.Library, roots: library_roots
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :pluteus, Pluteus.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # Required rather than defaulted to the catalogue's. The queue is separated so that its
  # polling does not share a pool with what a person is waiting for, and a deployment that
  # left this unset would get that sharing back without being told.
  jobs_database_url =
    System.get_env("JOBS_DATABASE_URL") ||
      raise """
      environment variable JOBS_DATABASE_URL is missing.
      It is the job queue's own database, which holds no catalogue and is not
      backed up. For example: ecto://USER:PASS@HOST/DATABASE
      """

  config :pluteus, Pluteus.Jobs.Repo,
    url: jobs_database_url,
    pool_size: String.to_integer(System.get_env("JOBS_POOL_SIZE") || "10"),
    log: false,
    socket_options: maybe_ipv6

  # Required for the reason the queue's is: the corpora are kept off the catalogue's server
  # so a bulk import does not compete with a person's request, and a deployment that
  # pointed this at the catalogue would undo that without being told.
  corpus_database_url =
    System.get_env("CORPUS_DATABASE_URL") ||
      raise """
      environment variable CORPUS_DATABASE_URL is missing.
      It is the corpora's own database, which holds published data the household
      keeps a copy of and is not backed up. For example: ecto://USER:PASS@HOST/DATABASE
      """

  config :pluteus, Pluteus.Corpus.Repo,
    url: corpus_database_url,
    pool_size: String.to_integer(System.get_env("CORPUS_POOL_SIZE") || "10"),
    log: false,
    socket_options: maybe_ipv6

  config :pluteus, Pluteus.Corpus,
    directory:
      System.get_env("CORPUS_DIRECTORY") ||
        raise("""
        environment variable CORPUS_DIRECTORY is missing.
        It is where a corpus's files are fetched to and dropped into, and a dump runs to
        tens of gigabytes, so it is named rather than assumed.
        """)

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :pluteus, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  storage_root =
    System.get_env("STORAGE_ROOT") ||
      raise """
      environment variable STORAGE_ROOT is missing.
      It names the directory primary storage writes asset bytes under.
      """

  config :pluteus, Pluteus.Storage, root: storage_root

  inbox =
    System.get_env("INBOX") ||
      raise """
      environment variable INBOX is missing.
      It names the directory the household drops files into for acquisition.
      """

  config :pluteus, Pluteus.Ingest, inbox: inbox

  sidecar_url =
    System.get_env("SIDECAR_URL") ||
      raise """
      environment variable SIDECAR_URL is missing.
      It is where the analysing sidecar listens, such as http://sidecar:8000.
      """

  config :pluteus, Pluteus.Analysis.Sidecar, url: sidecar_url

  # Optional. Without it no MusicBrainz request is made and credits stay names.
  config :pluteus, Pluteus.Ingest.MusicBrainz, contact: System.get_env("MUSICBRAINZ_CONTACT")

  # App passwords are stored encrypted under this key (spec-07 §3.2). A deployment
  # restored without it, or started with another, cannot open the ones it holds, and
  # each has to be made again.
  app_password_key =
    case Base.decode64(System.get_env("APP_PASSWORD_KEY") || "") do
      {:ok, <<key::binary-size(32)>>} ->
        key

      _other ->
        raise """
        environment variable APP_PASSWORD_KEY is missing, or is not 32 bytes in base64.
        You can generate one by calling: openssl rand -base64 32
        """
    end

  config :pluteus, Pluteus.Principals.AppPassword, key: app_password_key

  forward_auth_issuer =
    System.get_env("FORWARD_AUTH_ISSUER") ||
      raise """
      environment variable FORWARD_AUTH_ISSUER is missing.
      It is the identity provider's canonical URL, the issuer half of every
      (issuer, subject) identity.
      """

  forward_auth_secret =
    System.get_env("FORWARD_AUTH_PROXY_SECRET") ||
      raise """
      environment variable FORWARD_AUTH_PROXY_SECRET is missing.
      The reverse proxy injects it on every request it forwards; without it no
      request can be told apart from one that bypassed the proxy.
      """

  config :pluteus, PluteusWeb.ForwardAuth,
    issuer: forward_auth_issuer,
    secret: forward_auth_secret

  config :pluteus, announce_onboarding: true

  config :pluteus, PluteusWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :pluteus, PluteusWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :pluteus, PluteusWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
