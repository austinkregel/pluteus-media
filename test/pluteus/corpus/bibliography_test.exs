defmodule Pluteus.Corpus.BibliographyTest do
  @moduledoc "Bibliography lookups from the held Open Library snapshot: editions, their works, and merged keys."

  use Pluteus.DataCase, async: false

  import Pluteus.OpenLibraryFixtures

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Bibliography

  setup do
    on_exit(fn -> File.rm_rf!(Path.join(Corpus.directory(), "open_library")) end)
  end

  test "spec-05 §9.3 an ISBN is answered with its edition and the edition's works" do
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

  test "spec-05 §9.3 a work since merged into another is answered as the one it became" do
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

  test "spec-05 §9.3 several editions carrying one ISBN are each answered" do
    held!([
      edition("OL2M", %{"isbn_13" => ["9780107716882"], "works" => [%{"key" => "/works/OL9W"}]}),
      edition("OL1M", %{"isbn_10" => ["0107716887"]})
    ])

    assert Bibliography.editions_with_isbn("9780107716882") == [
             %{"edition" => "OL1M", "works" => []},
             %{"edition" => "OL2M", "works" => ["OL9W"]}
           ]
  end

  test "spec-05 §9.3 an ISBN nothing carries is answered with nothing" do
    held!([edition("OL1M", %{"isbn_13" => ["9780107716882"]})])

    assert Bibliography.editions_with_isbn("9781098153991") == []
  end

  test "spec-05 §9.3 a redirect naming its location bare is followed as one naming its path" do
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

  test "spec-05 §9.3 a redirect naming something that is no work raises when it is followed" do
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

  test "spec-05 §9.3 redirects that return to a key already passed through raise" do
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
