defmodule Pluteus.Corpus.BibliographyTest do
  @moduledoc """
  An ISBN is answered from the household's copy of Open Library with the editions
  carrying it and the works they belong to, every merged key answered as what it became
  (spec-05 §9.3).

  Not async: each test imports a snapshot, which exchanges the `open_library` schema.
  """

  use Pluteus.DataCase, async: false

  import Pluteus.OpenLibraryFixtures

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Bibliography

  setup do
    on_exit(fn -> File.rm_rf!(Path.join(Corpus.directory(), "open_library")) end)
  end

  test "an ISBN is answered with its edition and the edition's works" do
    held!([
      edition("OL10000008M", %{
        "isbn_13" => ["9780107716882"],
        "works" => [%{"key" => "/works/OL14903346W"}]
      })
    ])

    assert Bibliography.editions_with_isbn("9780107716882") == [
             %{"edition" => "OL10000008M", "works" => ["OL14903346W"]}
           ]
  end

  test "a work since merged into another is answered as the one it became" do
    held!(
      [
        edition("OL1M", %{"isbn_13" => ["9780107716882"], "works" => [%{"key" => "/works/OL2W"}]})
      ],
      [redirect("/works/OL2W", "/works/OL3W"), redirect("/works/OL3W", "/works/OL4W")]
    )

    assert Bibliography.editions_with_isbn("9780107716882") == [
             %{"edition" => "OL1M", "works" => ["OL4W"]}
           ]
  end

  test "several editions carrying one ISBN are each answered" do
    held!([
      edition("OL2M", %{"isbn_13" => ["9780107716882"], "works" => [%{"key" => "/works/OL9W"}]}),
      edition("OL1M", %{"isbn_10" => ["0107716887"]})
    ])

    assert Bibliography.editions_with_isbn("9780107716882") == [
             %{"edition" => "OL1M", "works" => []},
             %{"edition" => "OL2M", "works" => ["OL9W"]}
           ]
  end

  test "an ISBN nothing carries is answered with nothing" do
    held!([edition("OL1M", %{"isbn_13" => ["9780107716882"]})])

    assert Bibliography.editions_with_isbn("9781098153991") == []
  end

  test "a redirect naming its location bare is followed as one naming its path" do
    held!(
      [
        edition("OL1M", %{"isbn_13" => ["9780107716882"], "works" => [%{"key" => "/works/OL2W"}]})
      ],
      [redirect("/works/OL2W", "OL3W")]
    )

    assert Bibliography.editions_with_isbn("9780107716882") == [
             %{"edition" => "OL1M", "works" => ["OL3W"]}
           ]
  end

  test "a redirect naming something that is no work raises when it is followed" do
    held!(
      [
        edition("OL1M", %{"isbn_13" => ["9780107716882"], "works" => [%{"key" => "/works/OL2W"}]})
      ],
      [redirect("/works/OL2W", "Diplomatarium Islandicum, Bd. 1")]
    )

    assert_raise RuntimeError,
                 ~r/the redirect from OL2W names "Diplomatarium Islandicum, Bd. 1", which is no work/,
                 fn -> Bibliography.editions_with_isbn("9780107716882") end
  end

  test "redirects that return to a key already passed through raise" do
    held!(
      [
        edition("OL1M", %{"isbn_13" => ["9780107716882"], "works" => [%{"key" => "/works/OL2W"}]})
      ],
      [redirect("/works/OL2W", "/works/OL3W"), redirect("/works/OL3W", "/works/OL2W")]
    )

    assert_raise RuntimeError, ~r/return to OL2W/, fn ->
      Bibliography.editions_with_isbn("9780107716882")
    end
  end
end
