defmodule Pluteus.Oidc do
  @moduledoc "Signs people in through an OpenID Connect provider."

  alias Oidcc.ProviderConfiguration.Worker
  alias Pluteus.Oidc.Registrar
  alias Pluteus.Oidc.Registration
  alias Pluteus.Repo

  @scopes ~w(openid profile email)

  @typedoc "The provider, how this deployment is its client, and the key its secrets are sealed under."
  @type config :: %{
          issuer: String.t(),
          client: {:given, String.t(), String.t()} | {:registered, String.t() | nil},
          key: binary() | nil
        }

  @typedoc "What a browser keeps between leaving for the provider and coming back."
  @type attempt :: %{state: String.t(), nonce: String.t(), verifier: String.t()}

  @typedoc "Who the provider says signed in, and the token saying so."
  @type arrival :: %{
          issuer: String.t(),
          subject: String.t(),
          email: String.t() | nil,
          id_token: String.t()
        }

  @spec config() :: config()
  def config do
    :pluteus
    |> Application.fetch_env!(__MODULE__)
    |> Map.new()
    |> Map.take([:issuer, :client, :key])
  end

  @doc "How long a session lasts from its sign-in."
  @spec session_seconds() :: pos_integer()
  def session_seconds,
    do: :pluteus |> Application.fetch_env!(__MODULE__) |> Keyword.fetch!(:session_seconds)

  @spec scopes() :: [String.t()]
  def scopes, do: @scopes

  @spec callback_url(String.t()) :: String.t()
  def callback_url(public_url), do: public_url <> "/auth/callback"

  @spec signed_out_url(String.t()) :: String.t()
  def signed_out_url(public_url), do: public_url <> "/auth/signed-out"

  @doc "The children that keep the provider's metadata and this deployment's registration."
  @spec children((-> String.t())) :: [Supervisor.child_spec()]
  def children(public_url) do
    [
      %{
        id: Registrar,
        start: {__MODULE__, :establish, [public_url]},
        restart: :temporary
      },
      worker(config(), __MODULE__.Provider)
    ]
  end

  @doc "Establishes the registration while the supervisor starts, and leaves no process."
  @spec establish((-> String.t())) :: :ignore
  def establish(public_url) do
    :ok = Registrar.establish!(config(), public_url.())
    :ignore
  end

  @spec worker(config(), atom()) :: Supervisor.child_spec()
  def worker(config, name) do
    Worker.child_spec(%{
      issuer: config.issuer,
      name: name,
      provider_configuration_opts: provider_options(config),
      backoff_type: :random_exponential
    })
  end

  @doc "Permits plain HTTP only for an issuer on the loopback address."
  @spec provider_options(config()) :: map()
  def provider_options(%{issuer: "http://127.0.0.1:" <> _port}),
    do: %{quirks: %{allow_unsafe_http: true}}

  def provider_options(_config), do: %{}

  @doc "The client this deployment is at the provider, as its identifier and secret."
  @spec client!(config()) :: {String.t(), String.t()}
  def client!(%{client: {:given, id, secret}}), do: {id, secret}

  def client!(%{client: {:registered, _token}} = config) do
    held = Repo.get!(Registration, config.issuer)
    {held.client_id, Registration.client_secret!(held, config.key)}
  end

  @doc "Where a browser goes to sign in, and what it keeps until it returns."
  @spec depart(config(), atom(), String.t()) :: {:ok, String.t(), attempt()} | {:error, term()}
  def depart(config, provider, public_url) do
    attempt = %{state: random(), nonce: random(), verifier: random()}
    {id, secret} = client!(config)

    options = %{
      redirect_uri: callback_url(public_url),
      scopes: @scopes,
      state: attempt.state,
      nonce: attempt.nonce,
      pkce_verifier: attempt.verifier,
      require_pkce: true
    }

    with {:ok, url} <- Oidcc.create_redirect_url(provider, id, secret, options),
         do: {:ok, IO.iodata_to_binary(url), attempt}
  end

  @doc "Who a returning browser is, from the code it brought and the attempt it kept."
  @spec arrive(config(), atom(), String.t(), String.t(), attempt()) ::
          {:ok, arrival()} | {:error, term()}
  def arrive(config, provider, public_url, code, attempt) do
    {id, secret} = client!(config)

    options = %{
      redirect_uri: callback_url(public_url),
      nonce: attempt.nonce,
      pkce_verifier: attempt.verifier,
      require_pkce: true,
      preferred_auth_methods: [:client_secret_basic],
      scope: @scopes
    }

    case Oidcc.retrieve_token(code, provider, id, secret, options) do
      {:ok, %Oidcc.Token{id: %Oidcc.Token.Id{token: token, claims: %{"sub" => subject} = claims}}}
      when is_binary(subject) and subject != "" ->
        {:ok, %{issuer: config.issuer, subject: subject, email: claims["email"], id_token: token}}

      {:ok, _without_identity} ->
        {:error, :no_id_token}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Where a browser goes to end its session at the provider."
  @spec leave(config(), atom(), String.t(), String.t()) :: {:ok, String.t()} | {:error, term()}
  def leave(config, provider, public_url, id_token) do
    {id, _secret} = client!(config)
    options = %{post_logout_redirect_uri: signed_out_url(public_url)}

    with {:ok, url} <- Oidcc.initiate_logout_url(id_token, provider, id, options),
         do: {:ok, IO.iodata_to_binary(url)}
  end

  defp random, do: 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
end
