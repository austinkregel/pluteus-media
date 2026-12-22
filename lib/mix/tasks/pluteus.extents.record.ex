defmodule Mix.Tasks.Pluteus.Extents.Record do
  @shortdoc "Records how much there is of every placed holding"

  @moduledoc "Records how much there is of every placed holding."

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
      |> Enum.map(&Place.record_extent/1)
      |> Enum.frequencies()

    recorded = Map.get(outcomes, :recorded, 0)
    already = Map.get(outcomes, :measured_already, 0)
    stated_none = Map.get(outcomes, :states_none, 0)

    Mix.shell().info("""
    #{recorded + already + stated_none} placed holdings read.
      #{recorded} were not measured, and now are.
      #{already} were measured already.
      #{stated_none} state no length their probe read, and carry none.
    """)
  end
end
