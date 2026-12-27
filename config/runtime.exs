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

with env when env != :test <- config_env(),
     stated when stated not in [nil, ""] <- System.get_env("LIBRARY_READING_HOURS") do
  reading_hours =
    with [from, until] <- String.split(stated, "-"),
         {:ok, from} <- Time.from_iso8601(from <> ":00"),
         {:ok, until} <- Time.from_iso8601(until <> ":00") do
      [from: from, until: until]
    else
      _malformed ->
        raise """
        environment variable LIBRARY_READING_HOURS is not HH:MM-HH:MM.
        It was #{inspect(stated)}.
        """
    end

  config :pluteus, Pluteus.Library.ReadingHours, reading_hours
end

with env when env != :test <- config_env(),
     stated when stated not in [nil, ""] <- System.get_env("LIBRARY_CORRUPTION_CHECKS") do
  checked? =
    case stated do
      "on" ->
        true

      "off" ->
        false

      _malformed ->
        raise """
        environment variable LIBRARY_CORRUPTION_CHECKS is not on or off.
        It was #{inspect(stated)}.
        """
    end

  config :pluteus, Pluteus.Assets, library_corruption_checks: checked?
end

if config_env() != :test do
  stated = fn name ->
    case System.get_env(name) do
      "" -> nil
      value -> value
    end
  end

  oidc_issuer =
    stated.("OIDC_ISSUER") ||
      raise """
      environment variable OIDC_ISSUER is missing.
      It is the OpenID Connect provider's issuer, such as https://auth.example.com.
      """

  oidc_client =
    case {stated.("OIDC_CLIENT_ID"), stated.("OIDC_CLIENT_SECRET"),
          stated.("OIDC_INITIAL_ACCESS_TOKEN")} do
      {nil, nil, token} ->
        {:registered, token}

      {id, secret, nil} when is_binary(id) and is_binary(secret) ->
        {:given, id, secret}

      {id, secret, nil} when is_nil(id) or is_nil(secret) ->
        raise "OIDC_CLIENT_ID and OIDC_CLIENT_SECRET are set together, and one is missing."

      {_id, _secret, _token} ->
        raise """
        OIDC_INITIAL_ACCESS_TOKEN is set beside OIDC_CLIENT_ID or OIDC_CLIENT_SECRET.
        A client is either given or registered by this deployment, not both.
        """
    end

  oidc_client_key =
    case {oidc_client, Base.decode64(stated.("OIDC_CLIENT_KEY") || "")} do
      {{:given, _id, _secret}, _unused} ->
        nil

      {{:registered, _token}, {:ok, <<key::binary-size(32)>>}} ->
        key

      {{:registered, _token}, _other} ->
        raise """
        environment variable OIDC_CLIENT_KEY is missing, or is not 32 bytes in base64.
        It encrypts the client this deployment registers with the provider.
        You can generate one by calling: openssl rand -base64 32
        """
    end

  config :pluteus, Pluteus.Oidc,
    issuer: oidc_issuer,
    client: oidc_client,
    key: oidc_client_key

  if hours = stated.("OIDC_SESSION_HOURS") do
    config :pluteus, Pluteus.Oidc, session_seconds: String.to_integer(hours) * 3_600
  end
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

  host =
    System.get_env("PHX_HOST") ||
      raise """
      environment variable PHX_HOST is missing.
      It is the host this deployment is reached at, which the provider returns a
      browser to after sign-in.
      """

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

  config :pluteus, announce_onboarding: true

  config :pluteus, PluteusWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base
end
