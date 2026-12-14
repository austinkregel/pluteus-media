defmodule Mix.Tasks.Pluteus.Companions.Record do
  @shortdoc "Places as companions the holdings whose names the registry now names as companions"

  @moduledoc """
  Reads every placed holding's file name against the registry's companions, and places as
  a companion each one the registry now names as one (spec-04 §4.6).

  Identification decides from its name whether a file is a companion. A holding placed
  before the registry named files of its name, such as a media manager's disc art or
  banner beside a release, was placed as a holding of its own, and is presented as one
  (spec-10 §12.2). This places it through placement's own path.

  Running it again changes nothing: a holding already a companion is left as it is. A
  holding whose category a person corrected is left as they said and counted apart, as is
  one that was purged.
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
