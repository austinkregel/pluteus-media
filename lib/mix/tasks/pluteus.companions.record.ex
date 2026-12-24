defmodule Mix.Tasks.Pluteus.Companions.Record do
  @shortdoc "Places as companions the holdings whose names the registry now names as companions"

  @moduledoc "Places as companions each placed holding the registry names as one."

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
      |> Enum.map(&Place.recognize_companion/1)
      |> Enum.frequencies()

    counted = fn outcome -> Map.get(outcomes, outcome, 0) end

    Mix.shell().info("""
    #{outcomes |> Map.values() |> Enum.sum()} placed holdings read.
      #{counted.(:recognized)} are named as companions, and are now placed as them.
      #{counted.(:already)} were companions already.
      #{counted.(:not_a_companion)} are named as no companion.
      #{counted.(:corrected)} are named as companions and a person said what they are, which stands.
      #{counted.(:purged)} were purged, and there is nothing left to place.
    """)
  end
end
