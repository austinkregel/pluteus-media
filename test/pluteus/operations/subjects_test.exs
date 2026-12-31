defmodule Pluteus.Operations.SubjectsTest do
  @moduledoc "What a failed job worked on, found from the job's arguments."

  use Pluteus.DataCase, async: false

  import Pluteus.IngestFixtures

  alias Pluteus.Analysis
  alias Pluteus.Catalog
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Operations.Subjects
  alias Pluteus.Workers

  setup do
    inbox = inbox!()
    drop!(inbox, "Coheed/a.flac", media!(:flac))
    [id] = inbox |> acquire_settled!() |> acquired()
    Place.place_due(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    item = Ingest.get_acquisition!(id).digital_item_id
    %{asset: id, work: Catalog.work_of(item)}
  end

  defp subject(worker, args), do: Subjects.of(inspect(worker), [%{id: 1, args: args}])[1]

  test "an analysis is of the file its input was read from, and that file's work", %{work: work} do
    [input] = Analysis.inputs()

    assert subject(Workers.AnalyseInput, %{"input_id" => input.input_id}) ==
             {:file, "inbox/Coheed/a.flac", work}
  end

  test "an analysis of a file whose record is no longer placed still names the file", %{
    asset: asset,
    work: work
  } do
    [input] = Analysis.inputs()

    asset
    |> Ingest.get_acquisition!()
    |> Acquisition.superseded_changeset(DateTime.utc_now())
    |> Repo.update!()

    assert subject(Workers.AnalyseInput, %{"input_id" => input.input_id}) ==
             {:file, "inbox/Coheed/a.flac", work}
  end

  test "a check is of its asset's file", %{asset: asset, work: work} do
    assert subject(Workers.VerifyAsset, %{"asset_id" => asset}) ==
             {:file, "inbox/Coheed/a.flac", work}
  end

  test "an image is of a holding, under its profile", %{work: work} do
    args = %{"subject_id" => work, "profile" => "row"}
    assert subject(Workers.GeneratePresentationAsset, args) == {:image, "row", work}
  end

  test "what is no longer held is gone" do
    missing = Ecto.UUID.generate()

    assert subject(Workers.AnalyseInput, %{"input_id" => missing}) == :gone
    assert subject(Workers.VerifyAsset, %{"asset_id" => missing}) == :gone

    args = %{"subject_id" => missing, "profile" => "row"}
    assert subject(Workers.GeneratePresentationAsset, args) == :gone
  end

  test "a corpus job is of its corpus, and of the file it fetched" do
    assert subject(Workers.FetchCorpusFile, %{"corpus" => "imdb", "file" => "title.basics.tsv.gz"}) ==
             {:corpus, "imdb", "title.basics.tsv.gz"}

    assert subject(Workers.ImportCorpus, %{"corpus" => "imdb"}) == {:corpus, "imdb", nil}
  end

  test "adopting new files is of the whole library" do
    assert subject(Workers.AdoptSighted, %{}) == :everything
  end
end
