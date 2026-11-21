defmodule Mix.Tasks.Pluteus.Issues.Record do
  @shortdoc "Records the label and carrier each placed track's container states"

  @moduledoc """
  Reads who issued every release already in the catalogue, and on what.

  Placement reads a track's label and carrier as it places the track, so releases placed
  before it read them carry neither, and a release surface has no label to name and no
  carrier to say it was ripped from. This reads them now, through placement's own path, so
  what it records is what placement would have.

  Running it again records nothing new: a release already related to its label, and a
  medium already carrying a carrier, are left as they are.

  A track whose container names neither is left alone and counted, because its label is
  unexamined rather than missed; a holding on no release is counted apart, and so is one
  that was purged.
  """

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
      |> Enum.map(&Place.record_issue/1)
      |> Enum.frequencies()

    recorded = Map.get(outcomes, :recorded, 0)
    stated_none = Map.get(outcomes, :states_none, 0)
    not_released = Map.get(outcomes, :not_released, 0)
    purged = Map.get(outcomes, :purged, 0)

    Mix.shell().info("""
    #{recorded + stated_none + not_released + purged} placed holdings read.
      #{recorded} name a label or a carrier, and their release now carries it.
      #{stated_none} are on a release and name neither.
      #{not_released} are on no release.
      #{purged} were purged, and there is nothing left to record it on.
    """)
  end
end
