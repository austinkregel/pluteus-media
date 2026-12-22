defmodule Mix.Tasks.Design.Build do
  @shortdoc "Generates the interface stylesheet from the design token file"

  @moduledoc "Writes `assets/css/tokens.css` from `priv/design`."

  use Mix.Task

  alias Pluteus.Design.Build

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")

    written = Build.write!()
    Mix.shell().info("Wrote #{Path.relative_to_cwd(written)}")
  end
end
