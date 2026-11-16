defmodule Pluteus.Matching.BookKeysTest do
  @moduledoc """
  A book's ISBN is read from the package document inside it and from a `metadata.opf`
  beside it, in each of the ways a package says an identifier is one, and checked
  (spec-05 §4.4, §9.3; criteria 12 and 23).

  Books are placed by the real pipeline from EPUBs made here.
  """

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Place
  alias Pluteus.Matching.BookKeys

  @t0 ~U[2026-11-16 12:00:00.000000Z]

  setup do
    %{inbox: inbox!()}
  end

  defp place!(inbox, files) do
    prefix = unique_prefix()
    for {path, bytes} <- files, do: drop!(inbox, Path.join(prefix, path), bytes)
    ids = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Map.new(ids, &{Path.relative_to(Ingest.get_acquisition!(&1).inbox_path, prefix), &1})
  end

  defp carried(id) do
    acquisition = Ingest.get_acquisition!(id)
    manifestation = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
    BookKeys.carried(acquisition, Ingest.location_for(id), manifestation)
  end

  defp book(inbox, identifiers, refinements \\ []) do
    %{"book.epub" => id} = place!(inbox, [{"book.epub", epub(package(identifiers, refinements))}])
    carried(id)
  end

  describe "§9.3. A package says an identifier is an ISBN, in each of four ways" do
    test "a value naming no scheme that is a number only a book is given", %{inbox: inbox} do
      assert book(inbox, [{"978-1-098-15399-1", ~s(id="pub-identifier")}]) ==
               {:ok, %{"isbn" => ["9781098153991"]}}
    end

    test "an EPUB 3 identifier-type refinement", %{inbox: inbox} do
      assert book(
               inbox,
               [{"1-4920-5220-5", ~s(id="pub-id")}],
               [
                 ~s(<meta refines="#pub-id" property="identifier-type" scheme="onix:codelist5">15</meta>)
               ]
             ) == {:ok, %{"isbn" => ["9781492052203"]}}
    end

    test "an EPUB 2 scheme attribute, in any case", %{inbox: inbox} do
      assert book(inbox, [{"0-8044-2957-X", ~s(opf:scheme="ISBN")}]) ==
               {:ok, %{"isbn" => ["9780804429573"]}}
    end

    test "a urn:isbn: value, or Calibre's isbn: prefix", %{inbox: inbox} do
      assert book(inbox, [{"urn:isbn:9781098150624", ""}]) ==
               {:ok, %{"isbn" => ["9781098150624"]}}

      assert book(inbox, [{"isbn:9781098150624", ""}]) == {:ok, %{"isbn" => ["9781098150624"]}}
    end

    test "an identifier claiming nothing is not an ISBN", %{inbox: inbox} do
      assert book(inbox, [
               {"http://www.gutenberg.org/1342", ~s(opf:scheme="URI")},
               {"urn:uuid:3f0e8c1a-8f1d-4a1e-9c1e-2b3c4d5e6f70", ""}
             ]) == {:ok, %{}}
    end
  end

  describe "§4.4, §5.4. What cannot be keyed is said" do
    test "an ISBN that does not check is a finding's evidence", %{inbox: inbox} do
      assert book(inbox, [{"978-1-098-15399-2", ""}]) ==
               {:error,
                {"identifier_malformed", %{"scheme" => "isbn", "values" => ["978-1-098-15399-2"]}}}
    end

    test "two different ISBNs contradict each other", %{inbox: inbox} do
      assert book(inbox, [{"9781098153991", ""}, {"isbn:9781098150624", ""}]) ==
               {:error,
                {"identifiers_contradict",
                 %{"scheme" => "isbn", "values" => ["9781098153991", "9781098150624"]}}}
    end

    test "one ISBN stated in both its forms is one", %{inbox: inbox} do
      assert book(inbox, [{"9780804429573", ""}, {"0-8044-2957-X", ~s(opf:scheme="ISBN")}]) ==
               {:ok, %{"isbn" => ["9780804429573"]}}
    end
  end

  describe "§9.3. A metadata.opf beside a book states its ISBN too" do
    test "read from the companion placement linked to the book", %{inbox: inbox} do
      beside = package([{"isbn:9781098150624", ~s(id="calibre_id")}])

      %{"book.epub" => id} =
        place!(inbox, [
          {"book.epub", epub(package([{"urn:uuid:3f0e8c1a-8f1d-4a1e-9c1e-2b3c4d5e6f70", ""}]))},
          {"metadata.opf", beside}
        ])

      assert carried(id) == {:ok, %{"isbn" => ["9781098150624"]}}
    end

    test "a metadata companion of another name is another kind of document, and not read", %{
      inbox: inbox
    } do
      # A `.plexmatch` beside a text file, as the development library holds one: not XML.
      %{"notes.txt" => id} =
        place!(inbox, [
          {"notes.txt", "Torrent downloaded from somewhere.\n"},
          {".plexmatch", "title: King of the Hill\nyear: 1997\n"}
        ])

      manifestation =
        Repo.get!(DigitalItem, Ingest.get_acquisition!(id).digital_item_id).manifestation_id

      assert [_plexmatch] = Catalog.associated(manifestation, Place.companion_link("metadata"))

      assert carried(id) == {:ok, %{}}
    end

    test "a metadata.opf that will not parse is said", %{inbox: inbox} do
      %{"book.epub" => id} =
        place!(inbox, [
          {"book.epub", epub(package([{"urn:uuid:3f0e8c1a-8f1d-4a1e-9c1e-2b3c4d5e6f70", ""}]))},
          {"metadata.opf", "<package><metadata>"}
        ])

      assert {:error, {"package_unreadable", %{"unreadable" => unreadable}}} = carried(id)
      assert unreadable =~ "metadata.opf"
    end
  end
end
