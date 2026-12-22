import Config

if System.get_env("PHX_SERVER") do
  config :pluteus, PluteusWeb.Endpoint, server: true
end

config :pluteus, PluteusWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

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
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6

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

  config :pluteus, Pluteus.Ingest.MusicBrainz, contact: System.get_env("MUSICBRAINZ_CONTACT")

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
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base
end
