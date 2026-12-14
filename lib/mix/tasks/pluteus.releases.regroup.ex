defmodule Mix.Tasks.Pluteus.Releases.Regroup do
  @shortdoc "Brings tracks on a release of their own together into the release their evidence names"

  @moduledoc """
  Moves every placed track that is alone on its release into the release its evidence
  names, and links the covers and other companions beside them to that release.

  Running it again changes nothing.
  """

  use Mix.Task

  import Ecto.Query

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.start")

    regrouped =
      from(a in Acquisition,
        where: a.state == :placed and a.media_class == :audio,
        order_by: a.id
      )
      |> Repo.all()
      |> Enum.map(&{&1, Place.regroup(&1)})

    regrouped
    |> Enum.filter(fn {_track, outcome} -> outcome in [:became, :joined] end)
    |> Enum.map(fn {track, _outcome} -> {track.root, track.inbox_directory} end)
    |> Enum.uniq()
    |> Enum.each(fn {root, directory} -> Place.link_companions(root, directory) end)

    outcomes = Enum.frequencies_by(regrouped, &elem(&1, 1))

    Mix.shell().info("""
    #{length(regrouped)} placed tracks read.
      #{outcomes[:became] || 0} brought their release to the album their files name.
      #{outcomes[:joined] || 0} joined one of those albums.
      #{outcomes[:position_taken] || 0} stay apart, because another file has their place.
      #{outcomes[:unchanged] || 0} were left as they were.
    """)
  end
end
