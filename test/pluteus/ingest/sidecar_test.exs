defmodule Pluteus.Ingest.SidecarTest do
  @moduledoc "What the documents beside a file say about it."

  use Pluteus.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Pluteus.IngestFixtures

  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Sidecar
  alias Pluteus.Lifecycle
  alias Pluteus.Principals

  @episode """
  <details>
    <title>Overlord - 4x01 - Sorcerer Kingdom</title>
    <series_name>Overlord</series_name>
    <season_number>04</season_number>
    <episode_number>01</episode_number>
  </details>
  """

  @album "<album><title>Recovery</title><label>Aftermath</label></album>"

  setup do
    %{inbox: inbox!()}
  end

  defp filed!(inbox, files),
    do: for({path, bytes} <- files, do: drop!(inbox, path, bytes))

  test "a document says nothing of the files beside the one it is named after",
       %{inbox: inbox} do
    filed!(inbox, %{
      "Season 4/Overlord - S04E01.mkv" => "one",
      "Season 4/Overlord - S04E01.xml" => @episode,
      "Season 4/Overlord - S04E08.mkv" => "eight"
    })

    assert {:ok, %{category: "television_episode", fields: %{"episode_number" => "01"}}} =
             Sidecar.evidence(inbox, "Season 4/Overlord - S04E01.mkv")

    assert Sidecar.evidence(inbox, "Season 4/Overlord - S04E08.mkv") ==
             {:ok, %{category: nil, fields: %{}}}
  end

  test "a document named after nothing describes the one file beside it", %{inbox: inbox} do
    filed!(inbox, %{
      "Aladdin (1992)/Aladdin.1992.1080p.mkv" => "a film",
      "Aladdin (1992)/movie.nfo" => "<movie><title>Aladdin</title></movie>"
    })

    assert Sidecar.evidence(inbox, "Aladdin (1992)/Aladdin.1992.1080p.mkv") ==
             {:ok, %{category: "film", fields: %{"title" => "Aladdin"}}}
  end

  test "an album's title is read as the album's, and a show's as the show's", %{inbox: inbox} do
    filed!(inbox, %{
      "Recovery/about.txt" => "notes",
      "Recovery/album.nfo" => @album,
      "Pinwheel/01.mkv" => "an episode",
      "Pinwheel/tvshow.nfo" => "<tvshow><title>Pinwheel</title></tvshow>"
    })

    assert Sidecar.evidence(inbox, "Recovery/about.txt") ==
             {:ok, %{category: nil, fields: %{"album" => "Recovery", "label" => "Aftermath"}}}

    assert Sidecar.evidence(inbox, "Pinwheel/01.mkv") ==
             {:ok, %{category: nil, fields: %{"showtitle" => "Pinwheel"}}}
  end

  test "a document about the file that cannot be read is named", %{inbox: inbox} do
    filed!(inbox, %{
      "A Film/A Film.mkv" => "a film",
      "A Film/A Film.nfo" => "<movie><title>A Film</title>"
    })

    assert {:error, {"document_beside_unreadable", %{"document" => "A Film/A Film.nfo"} = said}} =
             Sidecar.evidence(inbox, "A Film/A Film.mkv")

    assert %{"line" => 1, "error" => _parser_words} = said
  end

  test "a damaged document about another file is nothing to this one", %{inbox: inbox} do
    filed!(inbox, %{
      "Films/One.mkv" => "one",
      "Films/One.nfo" => "<movie><title>One</title>",
      "Films/Two.mkv" => "two"
    })

    assert Sidecar.evidence(inbox, "Films/Two.mkv") == {:ok, %{category: nil, fields: %{}}}
  end

  test "a file whose document cannot be read waits, with a finding, until it can",
       %{inbox: inbox} do
    filed!(inbox, %{
      "movies/A Film/A Film.mkv" => media!(:film),
      "movies/A Film/A Film.nfo" => "<movie><title>A Film</title>"
    })

    acquire_settled!(inbox, ~U[2026-09-18 12:00:00.000000Z])
    [film] = Ingest.acquisitions_from("movies/A Film/A Film.mkv")

    assert [%Finding{kind: "document_beside_unreadable", stage: :examine, detail: detail}] =
             Ingest.findings_for_acquisition(film.id)

    assert detail["document"] == "movies/A Film/A Film.nfo"
    assert File.exists?(Path.join(inbox, "movies/A Film/A Film.mkv"))

    File.write!(
      Path.join(inbox, "movies/A Film/A Film.nfo"),
      "<movie><title>A Film</title></movie>"
    )

    acquire_settled!(inbox, ~U[2026-09-18 13:00:00.000000Z])

    assert [%{state: :identified, container_tags: %{"title" => "A Film"}}] =
             Ingest.acquisitions_from("movies/A Film/A Film.mkv")

    refute Repo.exists?(
             from f in Finding, where: f.acquisition_id == ^film.id and is_nil(f.cleared_at)
           )
  end

  test "a document taken from the inbox speaks while it is held, and not once it is deleted",
       %{inbox: inbox} do
    filed!(inbox, %{
      "movies/Aladdin (1992)/Aladdin.1992.mkv" => media!(:film),
      "movies/Aladdin (1992)/movie.nfo" => "<movie><title>Aladdin</title></movie>"
    })

    acquire_settled!(inbox, ~U[2026-09-18 12:00:00.000000Z])
    place_all!(inbox)

    assert {:ok, %{fields: %{"title" => "Aladdin"}}} =
             Sidecar.evidence(inbox, "movies/Aladdin (1992)/Aladdin.1992.mkv")

    [document] = Ingest.acquisitions_from("movies/Aladdin (1992)/movie.nfo")
    {:ok, _recycling} = Lifecycle.recycle(document.digital_item_id, Principals.system!().id)

    assert Sidecar.evidence(inbox, "movies/Aladdin (1992)/Aladdin.1992.mkv") ==
             {:ok, %{category: nil, fields: %{}}}
  end

  test "a file taken from a directory still counts against a document named after neither",
       %{inbox: inbox} do
    filed!(inbox, %{
      "movies/Aladdin (1992)/Aladdin.1992.mkv" => media!(:film),
      "movies/Aladdin (1992)/movie.nfo" => "<movie><title>Aladdin</title></movie>"
    })

    acquire_settled!(inbox, ~U[2026-09-18 12:00:00.000000Z])
    filed!(inbox, %{"movies/Aladdin (1992)/Aladdin.trailer.mkv" => "a trailer"})

    assert Sidecar.evidence(inbox, "movies/Aladdin (1992)/Aladdin.trailer.mkv") ==
             {:ok, %{category: nil, fields: %{}}}
  end

  test "a directory that cannot be listed stops the pass", %{inbox: inbox} do
    File.write!(Path.join(inbox, "not a directory"), "a file")

    assert_raise File.Error, ~r/could not list/, fn ->
      Sidecar.evidence(inbox, "not a directory/film.mkv")
    end
  end
end
