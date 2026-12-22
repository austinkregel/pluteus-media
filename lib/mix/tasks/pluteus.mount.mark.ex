defmodule Mix.Tasks.Pluteus.Mount.Mark do
  @shortdoc "Marks this environment's roots as mounted"

  @moduledoc "Writes `.pluteus/mount-check` under primary storage and the inbox."

  use Mix.Task

  alias Pluteus.Storage.Mount

  @requirements ["app.config"]

  @impl Mix.Task
  def run(_args) do
    Mount.mark!()

    for {name, root} <- Mount.roots() do
      Mix.shell().info("marked #{name} at #{root}")
    end

    :ok
  end
end
