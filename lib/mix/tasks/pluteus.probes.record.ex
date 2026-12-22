defmodule Mix.Tasks.Pluteus.Probes.Record do
  @shortdoc "Records every placed holding's probe against the bytes it read"

  @moduledoc "Records each placed holding's probe against the bytes it read."

  use Mix.Task

  import Ecto.Query

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.start")

    outcomes =
      from(a in Acquisition, where: a.state == :placed, order_by: a.id)
      |> Repo.all()
      |> Enum.map(&Place.record_probe!/1)
      |> Enum.frequencies()

    recorded = Map.get(outcomes, :recorded, 0)
    already = Map.get(outcomes, :recorded_already, 0)
    stated_none = Map.get(outcomes, :states_none, 0)

    Mix.shell().info("""
    #{recorded + already + stated_none} placed holdings read.
      #{recorded} had no reading against their bytes, and now have.
      #{already} were recorded already.
      #{stated_none} carry no probe, and nothing was read from them.
    """)
  end
end
