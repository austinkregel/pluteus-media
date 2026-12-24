defmodule Mix.Tasks.Pluteus.Oidc.Register do
  @shortdoc "Registers this deployment as a new client of the provider"

  @moduledoc "Registers a client with OIDC_INITIAL_ACCESS_TOKEN, replacing the one held."

  use Mix.Task

  alias Pluteus.Oidc
  alias Pluteus.Oidc.Registrar

  @requirements ["app.start"]

  @impl Mix.Task
  def run(_args) do
    config = Oidc.config()

    case config.client do
      {:registered, token} when is_binary(token) ->
        registered = Registrar.register!(config, PluteusWeb.Endpoint.url(), token)
        Mix.shell().info("registered #{registered.client_id} with #{registered.issuer}")

      {:registered, nil} ->
        Mix.raise("OIDC_INITIAL_ACCESS_TOKEN is not set")

      {:given, id, _secret} ->
        Mix.raise("OIDC_CLIENT_ID gives this deployment the client #{id}")
    end
  end
end
