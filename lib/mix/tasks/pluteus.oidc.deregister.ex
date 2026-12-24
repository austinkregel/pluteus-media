defmodule Mix.Tasks.Pluteus.Oidc.Deregister do
  @shortdoc "Deletes this deployment's client at the provider"

  @moduledoc "Deletes the registered client at the provider, and the registration held for it."

  use Mix.Task

  alias Pluteus.Oidc
  alias Pluteus.Oidc.Registrar

  @requirements ["app.start"]

  @impl Mix.Task
  def run(_args) do
    config = Oidc.config()
    held = Registrar.held!(config)

    :ok = Registrar.deregister!(held, config)
    Mix.shell().info("deleted #{held.client_id} at #{held.issuer}")
  end
end
