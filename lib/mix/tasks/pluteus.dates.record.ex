defmodule Mix.Tasks.Pluteus.Dates.Record do
  @shortdoc "Records the date each placed holding's container states"

  @moduledoc "Records the issue date each placed holding's container states."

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
      |> Enum.map(&Place.record_date/1)
      |> Enum.frequencies()

    recorded = Map.get(outcomes, :recorded, 0)
    stated_none = Map.get(outcomes, :states_none, 0)

    Mix.shell().info("""
    #{recorded + stated_none} placed holdings read.
      #{recorded} state a date, and now carry it.
      #{stated_none} state none their form fixes, and carry none.
    """)
  end
end
