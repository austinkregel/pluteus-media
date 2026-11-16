defmodule Pluteus.Matching.BooksTest do
  @moduledoc """
  A book is matched by the ISBN it carries against the Open Library copy the household
  holds (spec-05 §7, §8.2, §8.4, §9.3; criteria 12 and 23).

  Books are placed by the real pipeline from EPUBs made here, and run through the key,
  resolve and apply stages against a small dump imported the way a real one is.

  Not async: holding a snapshot exchanges the `open_library` schema itself.
  """

  use Pluteus.DataCase, async: false

  import Ecto.Query, only: [from: 2]
  import Pluteus.IngestFixtures
  import Pluteus.OpenLibraryFixtures

  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Corpus
  alias Pluteus.Ingest
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.Books
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.Sources
  alias Pluteus.Principals

  @t0 ~U[2026-11-16 12:00:00.000000Z]

  @hardback "9780804429573"
  @ebook "9781098153991"
  @shared "9781098150624"
  @unheld "9781492052203"

  defp corpus_editions do
    [
      edition("OL1M", %{"isbn_13" => [@hardback], "works" => [%{"key" => "/works/OL1W"}]}),
      edition("OL2M", %{"isbn_13" => [@ebook], "works" => [%{"key" => "/works/OL9W"}]}),
      edition("OL3M", %{"isbn_13" => [@shared], "works" => [%{"key" => "/works/OL3W"}]}),
      edition("OL4M", %{"isbn_13" => [@shared], "works" => [%{"key" => "/works/OL4W"}]})
    ]
  end

  # OL9W was merged into OL1W, so the hardback and the ebook are one work.
  defp corpus_redirects, do: [redirect("/works/OL9W", "/works/OL1W")]

  setup do
    _system = Principals.system!()
    on_exit(fn -> File.rm_rf!(Path.join(Corpus.directory(), "open_library")) end)
    %{inbox: inbox!(), snapshot: held!(corpus_editions(), corpus_redirects())}
  end

  defp place!(inbox, files) do
    prefix = unique_prefix()
    for {path, bytes} <- files, do: drop!(inbox, Path.join(prefix, path), bytes)
    ids = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Map.new(ids, &{Path.relative_to(Ingest.get_acquisition!(&1).inbox_path, prefix), &1})
  end

  defp book(isbn), do: epub(package([{isbn, ~s(id="pub-identifier")}]))

  defp run_stages! do
    Books.key_due()
    Books.resolve_due()
    Books.apply_due()
  end

  defp manifestation(id),
    do: Repo.get!(DigitalItem, Ingest.get_acquisition!(id).digital_item_id).manifestation_id

  defp work(id) do
    Repo.one!(
      from x in Expression,
        join: e in Pluteus.Catalog.Embodiment,
        on: e.expression_id == x.id,
        where: e.manifestation_id == ^manifestation(id),
        select: x.work_id
    )
  end

  defp identifiers(res) do
    Repo.all(from n in Nomen, where: n.res_id == ^res and not is_nil(n.scheme))
    |> Enum.reject(&(&1.scheme == "category"))
    |> Map.new(&{&1.scheme, &1.nomen_string})
  end

  defp assigner(res, scheme),
    do:
      Repo.one!(
        from n in Nomen, where: n.res_id == ^res and n.scheme == ^scheme, select: n.assigner_id
      )

  describe "§9.3. An ISBN reaches the edition and the work without asking anyone" do
    test "the edition's identifier on the manifestation, the work's on the work", %{inbox: inbox} do
      %{"book.epub" => id} = place!(inbox, [{"book.epub", book("978-0-8044-2957-3")}])

      run_stages!()

      assert %{"isbn" => @hardback, "openlibrary_edition" => "OL1M"} =
               identifiers(manifestation(id))

      assert %{"openlibrary_work" => "OL1W"} = identifiers(work(id))
      assert assigner(manifestation(id), "openlibrary_edition") == Sources.agent!("open_library")
    end

    test "two editions of one work become one work, and stay two editions", %{inbox: inbox} do
      %{"hardback.epub" => hardback, "ebook.epub" => ebook} =
        place!(inbox, [{"hardback.epub", book(@hardback)}, {"ebook.epub", book(@ebook)}])

      run_stages!()

      # The ebook's edition names OL9W, which the publisher merged into OL1W.
      assert identifiers(manifestation(ebook))["openlibrary_edition"] == "OL2M"
      assert manifestation(hardback) != manifestation(ebook)

      [kept] = Lifecycle.live_among([work(hardback), work(ebook)]) |> MapSet.to_list()
      assert work(hardback) == kept and work(ebook) == kept
    end
  end

  describe "§5.2, §9.3. What the corpus does not settle is not written" do
    test "an ISBN the copy holds nothing for is recorded empty, and writes nothing", %{
      inbox: inbox
    } do
      %{"book.epub" => id} = place!(inbox, [{"book.epub", book(@unheld)}])

      run_stages!()

      assert identifiers(manifestation(id)) == %{}

      assert [%MatchRecord{state: :empty, scheme: "isbn"}] =
               Repo.all(from m in MatchRecord, where: m.res_id == ^manifestation(id))
    end

    test "an ISBN several editions carry writes the ISBN alone", %{inbox: inbox} do
      %{"book.epub" => id} = place!(inbox, [{"book.epub", book(@shared)}])

      run_stages!()

      assert identifiers(manifestation(id)) == %{"isbn" => @shared}
      assert identifiers(work(id)) == %{}

      [record] = Repo.all(from m in MatchRecord, where: m.res_id == ^manifestation(id))
      assert record.conclusion["editions"] == 2
    end

    test "a book carrying no ISBN is recorded empty, and not read again", %{inbox: inbox} do
      %{"book.epub" => id} =
        place!(inbox, [{"book.epub", epub(package([{"http://www.gutenberg.org/1342", ""}]))}])

      assert [{^id, :keyed}] = Books.key_due()
      assert Books.key_due() == []
    end
  end

  describe "§4.4. An ISBN that does not check is a finding, and holds the book back" do
    test "nothing is keyed, and the finding names the value", %{inbox: inbox} do
      %{"book.epub" => id} = place!(inbox, [{"book.epub", book("978-0-8044-2957-4")}])

      assert [{^id, :unkeyable}] = Books.key_due()

      assert [finding] = Ingest.findings_for_acquisition(id)
      assert finding.kind == "identifier_malformed"
      assert finding.detail["values"] == ["978-0-8044-2957-4"]

      assert Books.key_due() == []
    end
  end
end
