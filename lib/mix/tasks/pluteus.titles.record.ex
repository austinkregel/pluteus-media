defmodule Mix.Tasks.Pluteus.Titles.Record do
  @shortdoc "Takes the language off the titles of placed films, episodes and videos"

  @moduledoc """
  Names the works and the release of every placed video by its title, without the language
  of its first track.

  Names a person gave, and names from a source other than placement, are left alone.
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

    outcomes =
      from(a in Acquisition,
        where: a.state == :placed and a.media_class == :video,
        order_by: a.id
      )
      |> Repo.all()
      |> Enum.frequencies_by(&Place.retitle/1)

    Mix.shell().info("""
    #{outcomes |> Map.values() |> Enum.sum()} placed videos read.
      #{outcomes[:retitled] || 0} had a language in their title, and no longer do.
      #{outcomes[:unchanged] || 0} had none.
      #{outcomes[:purged] || 0} were purged.
    """)
  end
end
