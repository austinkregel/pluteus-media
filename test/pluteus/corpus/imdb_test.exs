defmodule Pluteus.Corpus.ImdbTest do
  @moduledoc """
  IMDb's datasets are fetched under their fixed names, dated by the run each states in a
  header of the publisher's own, and verified against the entity tag Amazon S3 serves
  each one under (spec-05 §5.7).

  Against a real HTTP server on this host laid out as the publisher serves the files,
  because what is under test is what it states and what the fetch makes of it.

  A verified snapshot is imported whole or not at all (spec-05 §5.7, §9.2). Not async:
  an import exchanges the `imdb` schema itself, which no other test may be reading at the
  time.
  """

  use Pluteus.DataCase, async: false

  import Pluteus.ImdbFixtures

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Acquire
  alias Pluteus.Corpus.Filmography
  alias Pluteus.Corpus.Imdb
  alias Pluteus.Corpus.Repo, as: CorpusRepo
  alias Pluteus.Ingest

  @corpus "imdb"
  @at ~U[2026-11-25 00:32:28Z]

  defmodule Server do
    @moduledoc false
    import Plug.Conn

    def init(served), do: served

    # Serves whatever path the test put in the agent, with the headers it gave.
    def call(conn, served) do
      {body, headers} = Agent.get(served, &Map.fetch!(&1, conn.request_path))

      headers
      |> Enum.reduce(conn, fn {name, value}, conn -> put_resp_header(conn, name, value) end)
      |> send_resp(200, body)
    end
  end

  setup do
    {:ok, served} = Agent.start_link(fn -> %{} end)

    {:ok, server} =
      Bandit.start_link(plug: {Server, served}, ip: {127, 0, 0, 1}, port: 0, startup_log: false)

    {:ok, {_address, port}} = ThousandIsland.listener_info(server)
    origin = "http://127.0.0.1:#{port}"

    on_exit(fn -> File.rm_rf!(Path.join(Corpus.directory(), @corpus)) end)

    %{served: served, origin: origin, options: [from: origin <> "/"]}
  end

  defp md5(bytes), do: :md5 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # The tag of a body uploaded in one part of a multipart upload, which is what a file
  # smaller than the publisher's part size is served under.
  defp one_part(body), do: md5(:crypto.hash(:md5, body)) <> "-1"

  @titles "the titles"
  @episodes "the episodes"

  # Both files as the publisher serves them: each stating its run and its tag, which
  # `stated` overrides per file.
  defp serve(served, stated \\ %{}) do
    files = %{"/title.basics.tsv.gz" => @titles, "/title.episode.tsv.gz" => @episodes}

    paths =
      Map.new(files, fn {path, body} ->
        said =
          Map.merge(
            %{"x-amz-meta-run-date" => "2026-11-24", "etag" => ~s("#{one_part(body)}")},
            Map.get(stated, path, %{})
          )

        headers = [{"last-modified", http_date(@at)} | Map.to_list(said)]
        {path, {body, headers}}
      end)

    Agent.update(served, &Map.merge(&1, paths))
  end

  defp http_date(datetime), do: Calendar.strftime(datetime, "%a, %d %b %Y %H:%M:%S GMT")

  describe "§5.7. A snapshot is the run both files state, each held to its tag" do
    test "dated by the run, and each file recorded with the tag it agreed with", %{
      served: served,
      origin: origin,
      options: options
    } do
      serve(served)

      assert {:ok, snapshot} = Acquire.fetch(@corpus, options)
      assert snapshot.stated_on == ~D[2026-11-24]
      assert snapshot.state == :verified

      assert snapshot.files["title.basics.tsv.gz"] == %{
               "url" => "#{origin}/title.basics.tsv.gz",
               "size" => byte_size(@titles),
               "last_modified" => "2026-11-25T00:32:28Z",
               "etag" => one_part(@titles)
             }

      assert snapshot.files["title.episode.tsv.gz"]["etag"] == one_part(@episodes)
    end

    test "a tag naming no parts is the whole file's MD5", %{served: served, options: options} do
      serve(served, %{
        "/title.basics.tsv.gz" => %{"etag" => ~s("#{md5(@titles)}")},
        "/title.episode.tsv.gz" => %{"etag" => ~s("#{md5(@episodes)}")}
      })

      assert {:ok, %{state: :verified} = snapshot} = Acquire.fetch(@corpus, options)
      assert snapshot.files["title.basics.tsv.gz"]["etag"] == md5(@titles)
    end

    test "a file whose bytes are not its tag's refuses the snapshot", %{
      served: served,
      options: options
    } do
      serve(served, %{"/title.episode.tsv.gz" => %{"etag" => ~s("#{one_part("other")}")}})

      assert {:refused, refused} = Acquire.fetch(@corpus, options)
      assert refused.refused_because == "digest_disagrees"
      assert Corpus.current(@corpus) == nil

      assert [finding] = Enum.filter(Ingest.open_findings(), &(&1.corpus == @corpus))

      assert finding.detail == %{
               "file" => "title.episode.tsv.gz",
               "algorithm" => "etag",
               "stated" => one_part("other"),
               "fetched" => one_part(@episodes),
               "stated_on" => "2026-11-24"
             }
    end

    test "files stating different runs begin nothing", %{served: served, options: options} do
      # The publisher regenerates the files one after the other.
      serve(served, %{"/title.episode.tsv.gz" => %{"x-amz-meta-run-date" => "2026-11-23"}})

      assert Acquire.begin(@corpus, options) ==
               {:error,
                {:dates_disagree,
                 %{"title.basics.tsv.gz" => "2026-11-24", "title.episode.tsv.gz" => "2026-11-23"}}}

      assert CorpusRepo.aggregate(Corpus.Snapshot, :count) == 0
    end

    test "a run that is no date begins nothing", %{served: served, options: options} do
      serve(served, %{
        "/title.basics.tsv.gz" => %{"x-amz-meta-run-date" => "yesterday"},
        "/title.episode.tsv.gz" => %{"x-amz-meta-run-date" => "yesterday"}
      })

      assert {:error, {:header_names_no_date, _stated}} = Acquire.begin(@corpus, options)
    end

    test "a tag stating more parts than the file makes begins nothing", %{
      served: served,
      options: options
    } do
      # The file is far smaller than one part, so a tag of seven parts says the publisher
      # uploads in parts of another size, which no digest of what arrives could agree with.
      serve(served, %{"/title.basics.tsv.gz" => %{"etag" => ~s("#{md5("x")}-7")}})

      assert Acquire.begin(@corpus, options) ==
               {:error,
                {:parts_disagree,
                 %{
                   "file" => "title.basics.tsv.gz",
                   "etag" => md5("x") <> "-7",
                   "length" => byte_size(@titles),
                   "parts" => 7
                 }}}
    end
  end

  defp rows(table), do: CorpusRepo.query!("SELECT * FROM imdb.#{table} ORDER BY 1").rows

  describe "§5.7, §9.2. An import holds each title's type and each episode's place" do
    test "staging begun, each table loaded in a step of its own, then exchanged" do
      titles = titles([{"tt0118375", "tvSeries"}, {"tt1154228", "tvEpisode"}])
      episodes = episodes([{"tt1154228", "tt0118375", 12, 8}, {"tt0620296", "tt0118375", 6, nil}])

      snapshot = verified(titles, episodes, ~D[2026-11-24])
      directory = Corpus.snapshot_directory(@corpus, ~D[2026-11-24])

      assert Imdb.import_snapshot(snapshot) == {:continuing, :begun}
      assert Imdb.import_snapshot(snapshot) == {:continuing, {:loaded, "title"}}
      assert Imdb.import_snapshot(snapshot) == {:continuing, {:loaded, "episode"}}
      assert %{state: :imported} = imported = Imdb.import_snapshot(snapshot)
      assert Corpus.current(@corpus).id == imported.id

      assert rows("title") == [["tt0118375", "tvSeries"], ["tt1154228", "tvEpisode"]]

      # A number the publisher leaves out is held as unknown.
      assert rows("episode") == [
               ["tt0620296", "tt0118375", 6, nil],
               ["tt1154228", "tt0118375", 12, 8]
             ]

      refute File.exists?(directory)
    end

    test "a lookup reads the snapshot in use until the exchange, and the new one after" do
      held!(titles([{"tt0118375", "tvSeries"}]), episodes([]), ~D[2026-10-24])
      later = verified(titles([{"tt0118375", "tvMiniSeries"}]), episodes([]), ~D[2026-11-24])

      for _step <- 1..3 do
        assert {:continuing, _step} = Imdb.import_snapshot(later)
        assert Filmography.type_of("tt0118375") == "tvSeries"
      end

      assert %{state: :imported} = Imdb.import_snapshot(later)
      assert Filmography.type_of("tt0118375") == "tvMiniSeries"
    end

    test "a title is answered by its type, and an episode by its series and numbers" do
      held!(
        titles([{"tt0118375", "tvSeries"}, {"tt1154228", "tvEpisode"}]),
        episodes([{"tt1154228", "tt0118375", 12, 8}])
      )

      assert Filmography.type_of("tt0118375") == "tvSeries"
      assert Filmography.type_of("tt9999999") == nil
      assert Filmography.episodes("tt0118375", 12, 8) == ["tt1154228"]
      assert Filmography.episodes("tt0118375", 12, 9) == []
    end

    test "a dataset whose header is not the publisher's is not what it claims, and raises" do
      snapshot = verified("tconst\ttitle\n", episodes([]), ~D[2026-11-24])
      assert {:continuing, :begun} = Imdb.import_snapshot(snapshot)

      assert_raise RuntimeError, ~r/which is not the publisher's header/, fn ->
        Imdb.import_snapshot(snapshot)
      end
    end

    test "an identifier not of the publisher's form raises" do
      snapshot = verified(titles([{"nm0000001", "tvSeries"}]), episodes([]), ~D[2026-11-24])
      assert {:continuing, :begun} = Imdb.import_snapshot(snapshot)

      assert_raise RuntimeError, ~r/is not a title identifier/, fn ->
        Imdb.import_snapshot(snapshot)
      end
    end

    test "a season that is neither a number nor left out raises" do
      bad = "tconst\tparentTconst\tseasonNumber\tepisodeNumber\ntt1154228\ttt0118375\tXII\t8\n"
      snapshot = verified(titles([]), bad, ~D[2026-11-24])
      assert {:continuing, :begun} = Imdb.import_snapshot(snapshot)
      assert {:continuing, {:loaded, "title"}} = Imdb.import_snapshot(snapshot)

      assert_raise RuntimeError, ~r/is neither a number nor left out/, fn ->
        Imdb.import_snapshot(snapshot)
      end
    end
  end
end
