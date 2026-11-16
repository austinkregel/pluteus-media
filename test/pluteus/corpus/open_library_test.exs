defmodule Pluteus.Corpus.OpenLibraryTest do
  @moduledoc """
  Open Library's dumps are fetched from the item its latest address redirects to, dated
  by the name of the file it redirects to, and verified against the SHA-1 the Internet
  Archive's file list states for each file (spec-05 §5.7).

  Against a real HTTP server on this host laid out as the publisher and the Internet
  Archive lay out a dump, because what is under test is what they state and what the
  fetch makes of it.

  A verified snapshot is imported whole or not at all (spec-05 §5.7, §9.3). Not async:
  an import exchanges the `open_library` schema itself, which no other test may be
  reading at the time.
  """

  use Pluteus.DataCase, async: false

  import Pluteus.OpenLibraryFixtures

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Acquire
  alias Pluteus.Corpus.OpenLibrary
  alias Pluteus.Corpus.Repo, as: CorpusRepo
  alias Pluteus.Ingest

  @corpus "open_library"
  @at ~U[2026-11-02 15:28:54Z]

  defmodule Server do
    @moduledoc false
    import Plug.Conn

    def init(served), do: served

    # Serves whatever path the test put in the agent: a body with the last-modified time
    # it announces, or a redirect.
    def call(conn, served) do
      case Agent.get(served, &Map.fetch!(&1, conn.request_path)) do
        {:redirect, location} ->
          conn |> put_resp_header("location", location) |> send_resp(302, "")

        {body, last_modified} ->
          conn
          |> put_resp_header("last-modified", http_date(last_modified))
          |> send_resp(200, body)
      end
    end

    defp http_date(datetime), do: Calendar.strftime(datetime, "%a, %d %b %Y %H:%M:%S GMT")
  end

  setup do
    {:ok, served} = Agent.start_link(fn -> %{} end)

    {:ok, server} =
      Bandit.start_link(plug: {Server, served}, ip: {127, 0, 0, 1}, port: 0, startup_log: false)

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    origin = "http://127.0.0.1:#{port}"

    on_exit(fn -> File.rm_rf!(Path.join(Corpus.directory(), @corpus)) end)

    %{
      served: served,
      origin: origin,
      options: [from: origin <> "/download/", redirect: origin <> "/data/latest.txt.gz"]
    }
  end

  defp sha1(bytes), do: :sha |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # A dump's item under `/download/ol_dump_<date>/`, its file list stating each file's
  # SHA-1 as the Internet Archive writes it, and the latest address redirecting to its
  # editions file. `stated` overrides what the list says of a file.
  defp dump(served, origin, date, files, stated \\ %{}) do
    item = "/download/ol_dump_#{date}/"

    listed =
      for {name, body} <- files do
        """
          <file name="#{name}" source="original">
            <mtime>1793632351</mtime>
            <size>#{byte_size(body)}</size>
            <md5>#{:md5 |> :crypto.hash(body) |> Base.encode16(case: :lower)}</md5>
            <sha1>#{Map.get(stated, name, sha1(body))}</sha1>
            <format>GZIP</format>
          </file>
        """
      end

    list = """
    <?xml version="1.0" encoding="UTF-8"?>
    <files>
      <file name="ol_dump_#{date}_files.xml" source="original">
        <format>Metadata</format>
        <md5>cbbc08b5129d407c72cafe98dde50bfc</md5>
        <summation>md5</summation>
      </file>
    #{listed}</files>
    """

    paths =
      files
      |> Map.new(fn {name, body} -> {item <> name, {body, @at}} end)
      |> Map.put(item <> "ol_dump_#{date}_files.xml", {list, @at})
      |> Map.put(
        "/data/latest.txt.gz",
        {:redirect, "#{origin}#{item}ol_dump_editions_#{date}.txt.gz"}
      )

    Agent.update(served, &Map.merge(&1, paths))
  end

  defp files(date) do
    [
      {"ol_dump_editions_#{date}.txt.gz", "the editions"},
      {"ol_dump_redirects_#{date}.txt.gz", "the redirects"}
    ]
  end

  describe "§5.7. A snapshot is the dump the latest address redirects to" do
    test "dated by the file's name, and each file recorded with the SHA-1 it agreed with", %{
      served: served,
      origin: origin,
      options: options
    } do
      dump(served, origin, "2026-10-31", files("2026-10-31"))

      assert {:ok, snapshot} = Acquire.fetch(@corpus, options)
      assert snapshot.stated_on == ~D[2026-10-31]
      assert snapshot.state == :verified

      assert snapshot.files["ol_dump_editions_2026-10-31.txt.gz"] == %{
               "url" =>
                 "#{origin}/download/ol_dump_2026-10-31/ol_dump_editions_2026-10-31.txt.gz",
               "size" => byte_size("the editions"),
               "last_modified" => "2026-11-02T15:28:54Z",
               "sha1" => sha1("the editions")
             }

      assert snapshot.files["ol_dump_redirects_2026-10-31.txt.gz"]["sha1"] ==
               sha1("the redirects")
    end

    test "a file whose SHA-1 is not the one listed refuses the snapshot", %{
      served: served,
      origin: origin,
      options: options
    } do
      file = "ol_dump_redirects_2026-10-31.txt.gz"
      dump(served, origin, "2026-10-31", files("2026-10-31"), %{file => sha1("other")})

      assert {:refused, refused} = Acquire.fetch(@corpus, options)
      assert refused.refused_because == "digest_disagrees"
      assert Corpus.current(@corpus) == nil

      assert [finding] = Enum.filter(Ingest.open_findings(), &(&1.corpus == @corpus))

      assert finding.detail == %{
               "file" => file,
               "algorithm" => "sha1",
               "stated" => sha1("other"),
               "fetched" => sha1("the redirects"),
               "stated_on" => "2026-10-31"
             }
    end

    test "a file list naming no entry for one of the files begins nothing", %{
      served: served,
      origin: origin,
      options: options
    } do
      dump(served, origin, "2026-10-31", Enum.take(files("2026-10-31"), 1))

      assert Acquire.begin(@corpus, options) ==
               {:error, {:no_checksum, "ol_dump_redirects_2026-10-31.txt.gz"}}

      assert Corpus.Repo.aggregate(Corpus.Snapshot, :count) == 0
    end

    test "a redirect to anything but one of the snapshot's files begins nothing", %{
      served: served,
      origin: origin,
      options: options
    } do
      for location <- [
            "#{origin}/download/ol_dump_2026-10-31/ol_dump_works_2026-10-31.txt.gz",
            "#{origin}/download/ol_dump_editions_2026-10-31.txt.gz",
            "https://elsewhere.example/download/ol_dump_2026-10-31/ol_dump_editions_2026-10-31.txt.gz"
          ] do
        Agent.update(served, &Map.put(&1, "/data/latest.txt.gz", {:redirect, location}))

        assert Acquire.begin(@corpus, options) == {:error, {:redirects_to_no_snapshot, location}}
      end

      assert Corpus.Repo.aggregate(Corpus.Snapshot, :count) == 0
    end

    test "a file fetched over several jobs comes from the item it began in", %{
      served: served,
      origin: origin,
      options: options
    } do
      dump(served, origin, "2026-10-31", files("2026-10-31"))
      {:ok, snapshot, [{editions, said} | _rest]} = Acquire.begin(@corpus, options)

      assert :paused =
               Acquire.fetch_file(snapshot, editions, said,
                 until: System.monotonic_time(:millisecond) - 1
               )

      # The publisher's next dump, published while this one was still arriving.
      dump(served, origin, "2026-11-30", files("2026-11-30"))

      assert {:fetched, fetched} = Acquire.fetch_file(snapshot, editions, said)
      assert fetched.stated_on == ~D[2026-10-31]
      assert fetched.files[editions]["sha1"] == sha1("the editions")
    end
  end

  defp rows(table) do
    CorpusRepo.query!("SELECT * FROM open_library.#{table} ORDER BY 1, 2").rows
  end

  describe "§5.7, §9.3. An import holds each edition's ISBNs and works, a step at a time" do
    test "extracted, transformed, each table loaded in a step of its own, then exchanged" do
      editions = [
        edition("OL10000008M", %{
          "isbn_10" => ["0107716887"],
          "isbn_13" => ["9780107716882"],
          "works" => [%{"key" => "/works/OL14903346W"}]
        }),
        edition("OL1000115M", %{
          "isbn_10" => ["0-8044-2957-X"],
          "works" => [%{"key" => "/works/OL451065W"}]
        }),
        edition("OL7M", %{"title" => "An edition stating no ISBN"})
      ]

      redirects = [
        redirect("/books/OL1M", "/books/OL10000008M"),
        redirect("/works/OL2W", "/works/OL451065W"),
        redirect("/authors/OL3A", "/authors/OL46053A")
      ]

      snapshot = verified(editions, redirects, ~D[2026-10-31])
      directory = Corpus.snapshot_directory(@corpus, ~D[2026-10-31])

      assert OpenLibrary.import_snapshot(snapshot) == {:continuing, :extracted}
      assert OpenLibrary.import_snapshot(snapshot) == {:continuing, :transformed}

      for table <- ~w(edition_isbn edition_work redirect) do
        assert OpenLibrary.import_snapshot(snapshot) == {:continuing, {:loaded, table}}
      end

      assert %{state: :imported} = imported = OpenLibrary.import_snapshot(snapshot)
      assert Corpus.current(@corpus).id == imported.id

      # An ISBN-10 and the ISBN-13 it is the same as are one row.
      assert rows("edition_isbn") == [
               ["9780107716882", "OL10000008M"],
               ["9780804429573", "OL1000115M"]
             ]

      assert rows("edition_work") == [
               ["OL10000008M", "OL14903346W"],
               ["OL1000115M", "OL451065W"]
             ]

      assert rows("redirect") == [["OL1M", "OL10000008M"], ["OL2W", "OL451065W"]]
      refute File.exists?(directory)
    end

    test "an ISBN an edition states that does not check is not held" do
      held!([
        edition("OL1M", %{"isbn_13" => ["9780107716883", "9780107716882"]})
      ])

      assert rows("edition_isbn") == [["9780107716882", "OL1M"]]
    end

    test "a lookup reads the snapshot in use until the exchange, and the new one after" do
      held!([edition("OL1M", %{"isbn_13" => ["9780107716882"]})], [], ~D[2026-09-30])
      later = verified([edition("OL2M", %{"isbn_13" => ["9780107716882"]})], [], ~D[2026-10-31])

      for _step <- 1..5 do
        assert {:continuing, _step} = OpenLibrary.import_snapshot(later)
        assert rows("edition_isbn") == [["9780107716882", "OL1M"]]
      end

      assert %{state: :imported} = OpenLibrary.import_snapshot(later)
      assert rows("edition_isbn") == [["9780107716882", "OL2M"]]
    end

    test "a redirect's location is held as the key it names, path or bare, or as written" do
      # Each form as the October 2026 dump writes one: with its path, bare, an edition
      # merged into an author, a line of free text with a tab in it, and a key written
      # with a trailing slash beside the record for the same work without one.
      held!([], [
        redirect("/books/OL1M", "/books/OL2M"),
        redirect("/books/OL3M", "OL4M"),
        redirect("/books/OL5M", "/authors/OL6120853A"),
        redirect("/books/OL7M", "Diplomatarium\tIslandicum, Bd. 1"),
        redirect("/works/OL16602671W", "/works/OL2292321W"),
        redirect("/works/OL16602671W/", "/works/OL2292321W")
      ])

      # Ordered by the database's collation, which sorts the slash after letters.
      assert rows("redirect") == [
               ["OL16602671W", "OL2292321W"],
               ["OL1M", "OL2M"],
               ["OL3M", "OL4M"],
               ["OL5M", "/authors/OL6120853A"],
               ["OL7M", "Diplomatarium\tIslandicum, Bd. 1"],
               ["/works/OL16602671W/", "OL2292321W"]
             ]
    end

    test "an edition the publisher keyed by its Internet Archive item is held by that key" do
      # One of the three such records in the October 2026 dump, as the publisher wrote it.
      held!([
        edition("ia:lonestar118timbe00wesl", %{
          "isbn_13" => ["9780515108668"],
          "isbn_10" => ["0515108669"],
          "ocaid" => "lonestar118timbe00wesl"
        })
      ])

      assert rows("edition_isbn") == [["9780515108668", "ia:lonestar118timbe00wesl"]]
    end

    test "a key not of the publisher's form is a dump that is not what it claims, and raises" do
      snapshot =
        verified([edition("not-a-key", %{"isbn_13" => ["9780107716882"]})], [], ~D[2026-10-31])

      assert {:continuing, :extracted} = OpenLibrary.import_snapshot(snapshot)

      assert_raise RuntimeError, ~r/is not a \/books\/OL…M key/, fn ->
        OpenLibrary.import_snapshot(snapshot)
      end
    end
  end
end
