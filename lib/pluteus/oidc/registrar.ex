defmodule Pluteus.Oidc.Registrar do
  @moduledoc "Registers this deployment as a provider's client, and reads, updates and deletes that registration."

  alias Oidcc.ProviderConfiguration
  alias Pluteus.Oidc
  alias Pluteus.Oidc.Registration
  alias Pluteus.Repo

  @timeout_ms 15_000

  @doc "Leaves the provider holding this deployment's client as it is addressed now, or raises."
  @spec establish!(Oidc.config(), String.t()) :: :ok
  def establish!(%{client: {:given, _id, _secret}}, _public_url), do: :ok

  def establish!(%{client: {:registered, token}} = config, public_url) do
    case {Repo.get(Registration, config.issuer), token} do
      {%Registration{} = held, _token} ->
        reconcile!(held, config, public_url)

      {nil, nil} ->
        raise "no client is configured for #{config.issuer}: set OIDC_CLIENT_ID and " <>
                "OIDC_CLIENT_SECRET, or OIDC_INITIAL_ACCESS_TOKEN"

      {nil, token} ->
        register!(config, public_url, token)
    end

    :ok
  end

  @doc "Registers a client, replacing any registration held for the issuer."
  @spec register!(Oidc.config(), String.t(), String.t()) :: Registration.t()
  def register!(config, public_url, token) do
    answer =
      case request(:post, registration_endpoint!(config), token, metadata(public_url)) do
        {201, answer} -> answer
        refused -> refuse!("registering with #{config.issuer}", refused)
      end

    %Registration{}
    |> Registration.changeset(Map.put(issued(answer), :issuer, config.issuer), config.key)
    |> Repo.insert!(
      on_conflict: {:replace_all_except, [:issuer, :inserted_at]},
      conflict_target: :issuer
    )
  end

  @doc "The registration held for the configured issuer, or raises."
  @spec held!(Oidc.config()) :: Registration.t()
  def held!(config) do
    Repo.get(Registration, config.issuer) ||
      raise "this deployment holds no registration with #{config.issuer}"
  end

  @doc "The client as the provider holds it."
  @spec read!(Registration.t(), Oidc.config()) :: map()
  def read!(%Registration{} = held, config) do
    case request(:get, held.client_uri, Registration.access_token!(held, config.key), nil) do
      {200, answer} -> answer
      refused -> refuse!("reading the registration with #{held.issuer}", refused)
    end
  end

  @doc "Deletes the client at the provider, and the registration held for it."
  @spec deregister!(Registration.t(), Oidc.config()) :: :ok
  def deregister!(%Registration{} = held, config) do
    case request(:delete, held.client_uri, Registration.access_token!(held, config.key), nil) do
      {204, _empty} -> Repo.delete!(held)
      refused -> refuse!("deleting the registration with #{held.issuer}", refused)
    end

    :ok
  end

  @doc "The metadata this deployment registers under its public address."
  @spec metadata(String.t()) :: %{String.t() => term()}
  def metadata(public_url) do
    %{
      "client_name" => "Pluteus",
      "redirect_uris" => [Oidc.callback_url(public_url)],
      "post_logout_redirect_uris" => [Oidc.signed_out_url(public_url)],
      "grant_types" => ["authorization_code"],
      "response_types" => ["code"],
      "scope" => Enum.join(Oidc.scopes(), " "),
      "token_endpoint_auth_method" => "client_secret_basic"
    }
  end

  defp reconcile!(held, config, public_url) do
    answer = read!(held, config)
    held = keep!(held, answer, config)
    wanted = metadata(public_url)

    if comparable(Map.take(answer, Map.keys(wanted))) == comparable(wanted),
      do: held,
      else: update!(held, wanted, config)
  end

  defp update!(held, wanted, config) do
    token = Registration.access_token!(held, config.key)

    case request(:put, held.client_uri, token, Map.put(wanted, "client_id", held.client_id)) do
      {200, answer} -> keep!(held, answer, config)
      refused -> refuse!("updating the registration with #{held.issuer}", refused)
    end
  end

  defp keep!(held, answer, config) do
    held |> Registration.changeset(issued(answer), config.key) |> Repo.update!()
  end

  defp issued(answer) do
    for {field, name} <- [
          client_id: "client_id",
          client_secret: "client_secret",
          access_token: "registration_access_token",
          client_uri: "registration_client_uri"
        ],
        value = answer[name],
        into: %{},
        do: {field, value}
  end

  defp comparable(metadata) do
    Map.new(metadata, fn
      {"scope", scope} when is_binary(scope) -> {"scope", scope |> String.split() |> Enum.sort()}
      {name, values} when is_list(values) -> {name, Enum.sort(values)}
      {name, value} -> {name, value}
    end)
  end

  defp registration_endpoint!(config) do
    case ProviderConfiguration.load_configuration(config.issuer, Oidc.provider_options(config)) do
      {:ok, {%{registration_endpoint: endpoint}, _expiry}} when is_binary(endpoint) ->
        endpoint

      {:ok, _without_registration} ->
        raise "#{config.issuer} offers no client registration: set OIDC_CLIENT_ID and " <>
                "OIDC_CLIENT_SECRET"

      {:error, reason} ->
        raise "#{config.issuer} did not answer discovery: #{inspect(reason)}"
    end
  end

  defp request(method, url, token, body) do
    headers = [
      {~c"authorization", ~c"Bearer #{token}"},
      {~c"accept", ~c"application/json"}
    ]

    arguments =
      if body,
        do: {String.to_charlist(url), headers, ~c"application/json", Jason.encode!(body)},
        else: {String.to_charlist(url), headers}

    options = [
      timeout: @timeout_ms,
      connect_timeout: @timeout_ms,
      autoredirect: false,
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    ]

    case :httpc.request(method, arguments, options, body_format: :binary) do
      {:ok, {{_version, 204, _reason}, _headers, _body}} -> {204, nil}
      {:ok, {{_version, status, _reason}, _headers, answer}} -> {status, read_body(answer)}
      {:error, reason} -> raise "#{url} did not answer: #{inspect(reason)}"
    end
  end

  defp read_body(answer) do
    case Jason.decode(answer) do
      {:ok, decoded} -> decoded
      {:error, _not_json} -> answer
    end
  end

  defp refuse!(doing, {401, answer}) do
    raise "#{doing} was refused with 401, #{said(answer)}. A new registration is made with " <>
            "mix pluteus.oidc.register and a fresh OIDC_INITIAL_ACCESS_TOKEN"
  end

  defp refuse!(doing, {status, answer}),
    do: raise("#{doing} was refused with #{status}, #{said(answer)}")

  defp said(%{"error" => error} = answer), do: "#{error}: #{answer["error_description"]}"
  defp said(_unexplained), do: "without an OAuth error"
end
