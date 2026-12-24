defmodule Mix.Tasks.Pluteus.Oidc.Show do
  @shortdoc "Prints this deployment's client as the provider holds it"

  @moduledoc "Prints the registered client's metadata, without its credentials."

  use Mix.Task

  alias Pluteus.Oidc
  alias Pluteus.Oidc.Registrar

  @requirements ["app.start"]

  @credentials ~w(client_secret registration_access_token)

  @impl Mix.Task
  def run(_args) do
    config = Oidc.config()

    config
    |> Registrar.held!()
    |> Registrar.read!(config)
    |> Map.drop(@credentials)
    |> Jason.encode!(pretty: true)
    |> Mix.shell().info()
  end
end
