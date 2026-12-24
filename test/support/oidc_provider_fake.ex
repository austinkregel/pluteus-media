defmodule Pluteus.OidcProviderFake do
  @moduledoc "An OpenID Connect provider on the loopback address, answering registration as aut.hair does."

  use Plug.Router, copy_opts_to_assign: :provider

  @server_issued ~w(registration_access_token registration_client_uri client_secret_expires_at
                    client_id_issued_at)

  @initial_access_token "initial-access-token"

  plug :match

  plug Plug.Parsers,
    parsers: [:urlencoded, :json],
    pass: ["*/*"],
    json_decoder: Jason

  plug :dispatch

  @type t :: %{issuer: String.t(), state: pid()}

  @doc "Starts a provider under the running test, and answers with its issuer."
  @spec start!() :: t()
  def start! do
    key = JOSE.JWK.generate_key({:rsa, 2048})

    state =
      ExUnit.Callbacks.start_supervised!(
        {Agent,
         fn ->
           %{
             issuer: nil,
             key: key,
             signing_key: key,
             clients: %{},
             codes: %{},
             requests: [],
             person: %{"sub" => "1", "email" => "ada@household.test"},
             claims: %{},
             without_id_token: false
           }
         end},
        id: make_ref()
      )

    listener =
      ExUnit.Callbacks.start_supervised!(
        {Bandit, plug: {__MODULE__, state}, ip: {127, 0, 0, 1}, port: 0, startup_log: false},
        id: make_ref()
      )

    {:ok, {_address, port}} = ThousandIsland.listener_info(listener)
    issuer = "http://127.0.0.1:#{port}"
    change(%{state: state}, :issuer, issuer)

    %{issuer: issuer, state: state}
  end

  @spec initial_access_token() :: String.t()
  def initial_access_token, do: @initial_access_token

  @doc "Changes what the provider holds or answers."
  @spec change(%{state: pid()}, atom(), term()) :: :ok
  def change(%{state: state}, field, value),
    do: Agent.update(state, &Map.replace!(&1, field, value))

  @doc "What the provider holds under a field."
  @spec held(%{state: pid()}, atom()) :: term()
  def held(%{state: state}, field), do: Agent.get(state, &Map.fetch!(&1, field))

  @doc "The registration requests received, as method and body, the earliest first."
  @spec requests(t()) :: [{String.t(), map()}]
  def requests(provider), do: provider |> held(:requests) |> Enum.reverse()

  get "/.well-known/openid-configuration" do
    issuer = held(%{state: conn.assigns.provider}, :issuer)

    json(conn, 200, %{
      issuer: issuer,
      authorization_endpoint: issuer <> "/authorize",
      token_endpoint: issuer <> "/token",
      jwks_uri: issuer <> "/jwks",
      end_session_endpoint: issuer <> "/logout",
      registration_endpoint: issuer <> "/register",
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code"],
      scopes_supported: ["openid", "profile", "email"],
      subject_types_supported: ["public"],
      id_token_signing_alg_values_supported: ["RS256"],
      token_endpoint_auth_methods_supported: ["client_secret_post", "client_secret_basic"],
      code_challenge_methods_supported: ["S256"]
    })
  end

  get "/jwks" do
    {_kind, public} =
      %{state: conn.assigns.provider} |> held(:key) |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()

    json(conn, 200, %{keys: [Map.merge(public, %{"kid" => "key", "use" => "sig"})]})
  end

  post "/register" do
    if bearer(conn) == @initial_access_token do
      record(conn.assigns.provider, conn)
      id = Integer.to_string(System.unique_integer([:positive]))

      client = %{
        "metadata" => conn.body_params,
        "secret" => "secret-#{id}",
        "token" => "registration-token-#{id}"
      }

      Agent.update(conn.assigns.provider, &put_in(&1, [:clients, id], client))

      json(
        conn,
        201,
        conn.assigns.provider
        |> information(id, client)
        |> Map.put("client_secret", client["secret"])
      )
    else
      unauthorized(conn, "An initial access token is required.")
    end
  end

  get "/register/:id" do
    managed(conn, conn.assigns.provider, id, fn client ->
      record(conn.assigns.provider, conn)
      json(conn, 200, information(conn.assigns.provider, id, client))
    end)
  end

  put "/register/:id" do
    managed(conn, conn.assigns.provider, id, fn client ->
      record(conn.assigns.provider, conn)

      cond do
        conn.body_params["client_id"] != id ->
          json(conn, 400, %{error: "invalid_client_metadata", error_description: "client_id"})

        Enum.any?(@server_issued, &Map.has_key?(conn.body_params, &1)) ->
          json(conn, 400, %{error: "invalid_client_metadata", error_description: "server issued"})

        true ->
          client = %{client | "metadata" => Map.delete(conn.body_params, "client_id")}
          Agent.update(conn.assigns.provider, &put_in(&1, [:clients, id], client))
          json(conn, 200, information(conn.assigns.provider, id, client))
      end
    end)
  end

  delete "/register/:id" do
    managed(conn, conn.assigns.provider, id, fn _client ->
      record(conn.assigns.provider, conn)
      Agent.update(conn.assigns.provider, &%{&1 | clients: Map.delete(&1.clients, id)})
      send_resp(conn, 204, "")
    end)
  end

  get "/authorize" do
    asked = fetch_query_params(conn).query_params
    client = held(%{state: conn.assigns.provider}, :clients)[asked["client_id"]]

    if client && asked["redirect_uri"] in client["metadata"]["redirect_uris"] &&
         asked["code_challenge_method"] == "S256" do
      code = "code-#{System.unique_integer([:positive])}"
      Agent.update(conn.assigns.provider, &put_in(&1, [:codes, code], asked))

      back = URI.encode_query(%{"code" => code, "state" => asked["state"]})

      conn
      |> put_resp_header("location", asked["redirect_uri"] <> "?" <> back)
      |> send_resp(302, "")
    else
      send_resp(conn, 400, "refused")
    end
  end

  post "/token" do
    params = conn.body_params
    {asked, state} = taken(conn.assigns.provider, params["code"])

    if asked && authenticated?(conn, state, asked) && proved?(asked, params) do
      answer = %{access_token: "access", token_type: "Bearer", expires_in: 60}

      json(
        conn,
        200,
        if(state.without_id_token,
          do: answer,
          else: Map.put(answer, :id_token, id_token(state, asked))
        )
      )
    else
      json(conn, 400, %{error: "invalid_grant"})
    end
  end

  match _ do
    send_resp(conn, 404, "")
  end

  defp taken(state, code) do
    Agent.get_and_update(state, fn held ->
      {asked, codes} = Map.pop(held.codes, code)
      {{asked, held}, %{held | codes: codes}}
    end)
  end

  defp authenticated?(conn, state, asked) do
    client = state.clients[asked["client_id"]]

    Plug.BasicAuth.parse_basic_auth(conn) == {asked["client_id"], client["secret"]}
  end

  defp proved?(asked, params) do
    challenge =
      :sha256 |> :crypto.hash(params["code_verifier"] || "") |> Base.url_encode64(padding: false)

    challenge == asked["code_challenge"] and params["redirect_uri"] == asked["redirect_uri"]
  end

  defp id_token(state, asked) do
    now = System.os_time(:second)

    claims =
      %{
        "iss" => state.issuer,
        "aud" => asked["client_id"],
        "iat" => now,
        "exp" => now + 3600,
        "nonce" => asked["nonce"]
      }
      |> Map.merge(state.person)
      |> Map.merge(state.claims)

    {_fields, token} =
      state.signing_key
      |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "key"}, claims)
      |> JOSE.JWS.compact()

    token
  end

  defp managed(conn, state, id, answer) do
    client = held(%{state: state}, :clients)[id]

    if client && bearer(conn) == client["token"],
      do: answer.(client),
      else: unauthorized(conn, "The registration access token is not valid for this client.")
  end

  defp information(state, id, client) do
    Map.merge(client["metadata"], %{
      "client_id" => id,
      "client_secret_expires_at" => 0,
      "registration_access_token" => client["token"],
      "registration_client_uri" => held(%{state: state}, :issuer) <> "/register/" <> id
    })
  end

  defp record(state, conn),
    do: Agent.update(state, &%{&1 | requests: [{conn.method, conn.body_params} | &1.requests]})

  defp bearer(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> token
      _none -> nil
    end
  end

  defp unauthorized(conn, description),
    do: json(conn, 401, %{error: "invalid_token", error_description: description})

  defp json(conn, status, body) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))
  end
end
