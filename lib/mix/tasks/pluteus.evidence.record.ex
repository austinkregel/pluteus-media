defmodule Mix.Tasks.Pluteus.Evidence.Record do
  @shortdoc "Reads again what the documents beside each file say about it"

  @moduledoc """
  Reads again what the metadata documents beside every identified or placed file state
  about it, and records it with `Pluteus.Ingest.Place.restate/2` where it differs from what
  was recorded.

  An archive's own documents are read at identification and are not read here, so archives
  are left alone. Running it again changes nothing.
  """

  use Mix.Task

  import Ecto.Query

  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Library
  alias Pluteus.Repo

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.start")

    outcomes =
      from(a in Acquisition,
        where: is_nil(a.companion_kind) and a.state in [:identified, :placed],
        where: a.media_class != :package,
        order_by: a.id
      )
      |> Repo.all()
      |> Enum.frequencies_by(&restated/1)

    Mix.shell().info("""
    #{outcomes |> Map.values() |> Enum.sum()} files read.
      #{outcomes[:restated] || 0} had evidence recorded that their documents do not state.
      #{outcomes[:unchanged] || 0} had what their documents state.
      #{outcomes[:purged] || 0} were purged.
    """)
  end

  defp restated(acquisition) do
    case Sidecar.evidence(lying_in(acquisition), acquisition.inbox_path) do
      {:ok, %{fields: fields}} ->
        Place.restate(acquisition, fields)

      {:error, {kind, detail}} ->
        Mix.raise("#{acquisition.inbox_path}: #{kind} #{inspect(detail)}")
    end
  end

  defp lying_in(%Acquisition{root: nil}), do: Ingest.inbox()
  defp lying_in(%Acquisition{root: name}), do: Library.root!(name)
end
