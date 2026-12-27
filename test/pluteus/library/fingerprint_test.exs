defmodule Pluteus.Library.FingerprintTest do
  @moduledoc "A large library file is placed from a sample, and read whole by a storage service."

  use PluteusWeb.ConnCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Ecto.Query, only: [from: 2]
  import Pluteus.DataCase, only: [queries_during: 1]
  import Pluteus.IngestFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Analysis
  alias Pluteus.Assets
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.PlayThrough
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Repo
  alias Pluteus.Representation
  alias Pluteus.Storage
  alias Pluteus.Storage.Mount
  alias Pluteus.StorageServices
  alias Pluteus.Workers.AdoptFromLibrary
  alias Pluteus.Workers.AdoptSighted
  alias Pluteus.Workers.AnalyseInput
  alias Pluteus.Workers.GeneratePresentationAsset
  alias Pluteus.Workers.NormalizeHoldings
  alias Pluteus.Workers.ScheduleAnalysis
  alias Pluteus.Workers.ScheduleVerification
  alias Pluteus.Workers.VerifyAsset
  alias PluteusWeb.ContentController

  @t0 ~U[2026-12-04 12:00:00.000000Z]
  @settle 60
  @padding 4 * 1_048_576

  setup do
    for key <- [Library, Adopt, ReadingHours, Ingest, Assets] do
      configured = Application.fetch_env!(:pluteus, key)
      on_exit(fn -> Application.put_env(:pluteus, key, configured) end)
    end

    music = a_root!("music")
    roots([music])

    %{music: music}
  end

  defp a_root!(name) do
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")
    on_exit(fn -> File.rm_rf!(path) end)

    %{name: name, path: path, verification_interval_seconds: 180 * 86_400}
  end

  defp roots(roots), do: configure(Library, roots: roots)

  defp configure(key, changed) do
    configured = Application.fetch_env!(:pluteus, key)
    Application.put_env(:pluteus, key, Keyword.merge(configured, changed))
  end

  defp close_reading_hours do
    now = Time.from_erl!(elem(:calendar.local_time(), 1))
    configure(ReadingHours, from: Time.add(now, 7_200), until: Time.add(now, 10_800))
  end

  defp filed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  defp a_large_track(track \\ 1) do
    tags = %{"album" => "An Album", "album_artist" => "An Artist", "track" => "#{track}"}
    media!(:flac, tags: tags) <> :crypto.strong_rand_bytes(@padding)
  end

  defp pass_at!(seconds, opts \\ []) do
    Adopt.pass([now: DateTime.add(@t0, seconds, :second), settle_seconds: @settle] ++ opts)
  end

  defp sighted_at!(seconds),
    do: Adopt.sighted(now: DateTime.add(@t0, seconds, :second), settle_seconds: @settle)

  defp placed!(root, relative, bytes) do
    filed!(root, relative, bytes)
    pass_at!(0)
    pass_at!(@settle)
    assert [{id, :placed}] = Place.place_due(inbox!())
    Repo.get!(Acquisition, id)
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  defp queued, do: Enum.map(all_enqueued(worker: VerifyAsset), & &1.args["asset_id"])

  defp fingerprinted_long_ago!(root) do
    ids = [root.name] |> an_approved_service!() |> read_all!()
    long_ago = DateTime.add(DateTime.utc_now(), -365, :day)

    Repo.update_all(from(a in Asset, where: a.id in ^ids), set: [verified_at: long_ago])
    ids
  end

  test "spec-04 §4.8 a large file is placed with a sample and no digest, and is not yet verified",
       %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())

    assert %Acquisition{state: :placed, digest: nil, digest_algorithm: nil} = placed
    assert placed.sample =~ ~r/\A[0-9a-f]{64}\z/

    assert %Asset{digest: nil, digest_algorithm: nil, verified_at: nil} =
             Repo.get!(Asset, placed.id)

    assert Assets.verifications_of(placed.id) == []
    assert placed.id in Enum.map(Assets.unverified(), & &1.id)
  end

  test "spec-04 §4.8 a small file is read whole at once", %{music: music} do
    bytes = media!(:flac, tags: %{"album" => "An Album", "track" => "1"})
    placed = placed!(music, "An Artist/An Album/01.flac", bytes)

    assert placed.digest == sha256(bytes)
    assert [%{outcome: :verified}] = Assets.verifications_of(placed.id)
  end

  test "spec-03 §5.3 the first reading of a large file records its digest", %{music: music} do
    bytes = a_large_track()
    placed = placed!(music, "An Artist/An Album/01.flac", bytes)

    assert [placed.id] == ["music"] |> an_approved_service!() |> read_all!()

    digest = sha256(bytes)
    assert %Asset{digest: ^digest, digest_algorithm: "sha-256"} = Repo.get!(Asset, placed.id)
    assert %Acquisition{digest: ^digest} = Repo.reload!(placed)
    assert [%{outcome: :verified}] = Assets.verifications_of(placed.id)
  end

  test "spec-11 §8.2 a check of a library file asks for it to be read and reads none of it",
       %{music: music} do
    bytes = a_large_track()
    placed = placed!(music, "An Artist/An Album/01.flac", bytes)
    service = an_approved_service!(["music"])
    read_all!(service)
    path = Path.join(music.path, "An Artist/An Album/01.flac")
    File.write!(path, binary_part(bytes, 0, byte_size(bytes) - 1) <> "x")
    File.touch!(path, placed.mtime)

    assert :ok = perform_job(VerifyAsset, %{asset_id: placed.id})

    assert [%{outcome: :verified}] = Assets.verifications_of(placed.id)
    assert MapSet.member?(Assets.checking([placed.id]), placed.id)

    read_all!(service)

    assert [%{outcome: :verified}, %{outcome: :mismatched}] = Assets.verifications_of(placed.id)
    refute MapSet.member?(Assets.checking([placed.id]), placed.id)
  end

  test "spec-03 §5.3 damage after the first reading is a mismatch", %{music: music} do
    bytes = a_large_track()
    placed = placed!(music, "An Artist/An Album/01.flac", bytes)
    service = an_approved_service!(["music"])
    read_all!(service)

    path = Path.join(music.path, "An Artist/An Album/01.flac")
    File.write!(path, binary_part(bytes, 0, byte_size(bytes) - 1) <> "x")
    File.touch!(path, placed.mtime)
    :ok = perform_job(VerifyAsset, %{asset_id: placed.id})
    read_all!(service)

    assert [%{outcome: :verified}, %{outcome: :mismatched}] = Assets.verifications_of(placed.id)
  end

  test "a file changed before its first check gets no digest", %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())
    File.touch!(Path.join(music.path, "An Artist/An Album/01.flac"), placed.mtime + 60)

    assert {:cancel, :replaced_in_its_library_root} =
             perform_job(VerifyAsset, %{asset_id: placed.id})

    assert %Asset{digest: nil} = Repo.get!(Asset, placed.id)
  end

  test "spec-04 §4.9 a large file moved before it had a digest is the same file", %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())

    File.rename!(
      Path.join(music.path, "An Artist/An Album/01.flac"),
      Path.join(music.path, "An Artist/An Album/01 - A Song.flac")
    )

    pass_at!(@settle * 2)

    assert %{"music" => %{files: [{_, {:moved, _}}], gone: []}} = pass_at!(@settle * 3)

    assert Repo.get!(Asset, placed.id).location ==
             "library:music:An Artist/An Album/01 - A Song.flac"
  end

  test "spec-04 §4.9 a file recorded with a digest and no sample is known by its digest when it moves",
       %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())
    ["music"] |> an_approved_service!() |> read_all!()
    Repo.update_all(from(a in Acquisition, where: a.id == ^placed.id), set: [sample: nil])

    File.rename!(
      Path.join(music.path, "An Artist/An Album/01.flac"),
      Path.join(music.path, "An Artist/An Album/01 - A Song.flac")
    )

    pass_at!(@settle * 2)

    assert %{"music" => %{files: [{_, {:moved, _}}]}} = pass_at!(@settle * 3)
    assert Repo.reload!(placed).sample == placed.sample
  end

  test "spec-04 §4.9 another file of the same size is not taken for one that left", %{
    music: music
  } do
    bytes = a_large_track()
    placed!(music, "An Artist/An Album/01.flac", bytes)
    File.rm!(Path.join(music.path, "An Artist/An Album/01.flac"))

    other = binary_part(bytes, 0, byte_size(bytes) - 1) <> <<255 - :binary.last(bytes)>>
    filed!(music, "An Artist/An Album/02.flac", other)
    pass_at!(@settle * 2)

    assert %{"music" => %{files: [{_, {:adopted, _}}], gone: [{_, :removed}]}} =
             pass_at!(@settle * 3)
  end

  test "spec-03 §5.2 a library file is queued for its check only in the reading hours",
       %{music: music} do
    configure(Assets, library_corruption_checks: true)
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())
    assert [placed.id] == fingerprinted_long_ago!(music)

    close_reading_hours()
    assert :ok = perform_job(ScheduleVerification, %{})
    refute placed.id in queued()

    configure(ReadingHours, from: ~T[00:00:00], until: ~T[00:00:00])
    assert :ok = perform_job(ScheduleVerification, %{})
    assert placed.id in queued()
  end

  test "spec-11 §6.1 a library file with no digest is not queued for a check", %{music: music} do
    configure(Assets, library_corruption_checks: true)
    placed!(music, "An Artist/An Album/01.flac", a_large_track())

    assert :ok = perform_job(ScheduleVerification, %{})

    assert queued() == []
  end

  test "spec-03 §5.2 library checks are queued no further than the bytes allowed",
       %{music: music} do
    for track <- 1..3,
        do: filed!(music, "An Artist/An Album/0#{track}.flac", a_large_track(track))

    pass_at!(0)
    pass_at!(@settle)
    Place.place_due(inbox!())
    configure(Assets, library_corruption_checks: true)
    assert [_, _, _] = fingerprinted_long_ago!(music)
    configure(ReadingHours, verification_bytes: @padding + 1)

    :ok = perform_job(ScheduleVerification, %{})
    assert [only] = queued()

    :ok = perform_job(ScheduleVerification, %{})
    assert [_only] = queued()

    :ok = perform_job(VerifyAsset, %{asset_id: only})
    Pluteus.Jobs.Repo.delete_all(Oban.Job)
    :ok = perform_job(ScheduleVerification, %{})
    assert queued() == []
  end

  test "spec-11 §6.1 the files that could be identical are the first read whole",
       %{music: music} do
    bytes = media!(:flac) <> :crypto.strong_rand_bytes(@padding)
    size = byte_size(bytes)
    differs_at_its_end = binary_part(bytes, 0, size - 1) <> <<255 - :binary.last(bytes)>>

    filed!(music, "An Artist/An Album/01.flac", bytes)
    filed!(music, "An Artist/Another Album/01.flac", bytes)
    filed!(music, "An Artist/A Third Album/01.flac", differs_at_its_end)
    filed!(music, "An Artist/A Fourth Album/01.flac", bytes <> "longer")
    pass_at!(0)
    pass_at!(@settle)

    assert [placed: 4] =
             inbox!() |> Place.place_due() |> Enum.frequencies_by(&elem(&1, 1)) |> Map.to_list()

    {:ok, given} = ["music"] |> an_approved_service!() |> StorageServices.claim(["music"])

    assert ["An Artist/An Album/01.flac", "An Artist/Another Album/01.flac"] ==
             given |> Enum.take(2) |> Enum.map(& &1.path) |> Enum.sort()

    assert length(given) == 4
  end

  test "spec-03 §5.2 with corruption checks off, no library file is read again or counted late",
       %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())
    assert [placed.id] == ["music"] |> an_approved_service!() |> read_all!()
    years_on = DateTime.add(DateTime.utc_now(), 730, :day)

    assert placed.id in Enum.map(Assets.unverified(years_on), & &1.id)
    assert Repo.all(Assets.library_due_query(years_on)) == []
    assert Assets.overdue(years_on) == []

    configure(Assets, library_corruption_checks: true)
    assert [%Asset{}] = Repo.all(Assets.library_due_query(years_on))
    assert [%{asset_id: id}] = Assets.overdue(years_on)
    assert id == placed.id
  end

  test "a library recording is played through only in the reading hours", %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", media!(:flac))

    close_reading_hours()
    assert PlayThrough.pass() == []

    configure(ReadingHours, from: ~T[00:00:00], until: ~T[00:00:00])
    assert [{id, _outcome}] = PlayThrough.pass()
    assert id == placed.id
  end

  test "no waveform is queued at ingest for a library recording", %{music: music} do
    placed!(music, "An Artist/An Album/01.flac", media!(:flac))
    :ok = perform_job(NormalizeHoldings, %{})

    profiles = Enum.map(all_enqueued(worker: GeneratePresentationAsset), & &1.args["profile"])
    assert "image-160" in profiles
    refute "waveform-overview-1000" in profiles
  end

  test "a file with no digest is served with a validator of its size and time", %{
    conn: conn,
    music: music
  } do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())
    asset = Repo.get!(Asset, placed.id)

    assert conn |> ContentController.serve(asset) |> get_resp_header("etag") ==
             [~s("#{placed.size}-#{placed.mtime}")]
  end

  test "a file with no digest represents it as not yet examined", %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())
    Normalize.normalize_due(fn _class -> nil end)

    %{"own" => said} = Res |> Repo.get!(placed.id) |> Representation.of(%Profile{})
    assert said["digest"] == %{"state" => "not_yet_examined"}
    assert said["digest_algorithm"] == %{"state" => "not_yet_examined"}
  end

  test "spec-04 §5.4 a library recording is queued for analysis only in the reading hours",
       %{music: music} do
    placed!(music, "An Artist/An Album/01.flac", media!(:flac, tags: %{"album" => "An Album"}))
    placed!(music, "An Artist/An Album/02.flac", media!(:flac, tags: %{"album" => "An Album"}))
    Normalize.normalize_due(fn _class -> nil end)
    tools = length(Analysis.tools())

    close_reading_hours()
    assert :ok = perform_job(ScheduleAnalysis, %{})
    assert all_enqueued(worker: AnalyseInput) == []

    configure(ReadingHours, from: ~T[00:00:00], until: ~T[00:00:00], analysis_bytes: 1)

    for _again <- 1..2 do
      assert :ok = perform_job(ScheduleAnalysis, %{})
      assert length(all_enqueued(worker: AnalyseInput)) == tools
    end
  end

  test "each root takes its turn at adoption", %{music: music} do
    films = a_root!("films")
    roots([music, films])
    configure(Adopt, at_once: 1)
    for n <- 1..3, do: filed!(music, "An Artist/An Album/0#{n}.flac", media!(:flac))
    for n <- 1..3, do: filed!(films, "A Film (199#{n})/0#{n}.flac", media!(:flac))

    pass_at!(0)
    pass_at!(@settle)

    assert ~w(films music films music films music) ==
             Repo.all(from a in Acquisition, order_by: a.id, select: a.root)
  end

  test "spec-04 §4.8 what one walk listed is adopted behind waiting work until none is left",
       %{music: music} do
    configure(Ingest, settle_seconds: 0)
    filed!(music, "An Artist/An Album/01.flac", media!(:flac))

    assert :ok = perform_job(AdoptFromLibrary, %{})
    assert_enqueued(worker: AdoptSighted)

    configure(Library, adopt_budget_seconds: 0)
    assert {:snooze, 1} = perform_job(AdoptSighted, %{})

    configure(Library, adopt_budget_seconds: 60)
    assert :ok = perform_job(AdoptSighted, %{})
    assert Repo.exists?(from a in Acquisition, where: a.root == "music")
  end

  test "a listed file waits until it has settled", %{music: music} do
    filed!(music, "An Artist/An Album/01.flac", media!(:flac))
    pass_at!(0)

    assert sighted_at!(@settle - 1) == :settling
    refute Repo.exists?(Acquisition)
    assert sighted_at!(@settle) == :done
    assert Repo.exists?(from a in Acquisition, where: a.root == "music")
  end

  test "a listed file that has changed or gone is left to the walk", %{music: music} do
    changed = filed!(music, "An Artist/An Album/01.flac", media!(:flac))
    gone = filed!(music, "An Artist/An Album/02.flac", media!(:flac))
    pass_at!(0)

    File.write!(changed, media!(:flac) <> "more")
    File.rm!(gone)

    assert sighted_at!(@settle) == :done
    refute Repo.exists?(Acquisition)

    pass_at!(@settle)
    assert sighted_at!(2 * @settle) == :done
    assert ["An Artist/An Album/01.flac"] = Repo.all(from a in Acquisition, select: a.inbox_path)
  end

  test "a listed file that cannot be read is left to the walk, with a finding", %{music: music} do
    path = filed!(music, "An Artist/An Album/01.flac", media!(:flac))
    pass_at!(0)
    File.rm!(path)
    File.rmdir!(Path.dirname(path))
    File.write!(Path.dirname(path), "")

    assert sighted_at!(@settle) == :done
    refute Repo.exists?(Acquisition)

    assert [%{kind: "library_file_unreadable"}] =
             Repo.all(from f in Finding, where: is_nil(f.cleared_at))
  end

  test "spec-04 §4.9 a listed file that could be one that moved is left to the walk",
       %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())

    File.rename!(
      Path.join(music.path, "An Artist/An Album/01.flac"),
      Path.join(music.path, "An Artist/An Album/01 - A Song.flac")
    )

    assert %{"music" => %{walk_again: :once_settled}} = pass_at!(@settle * 2)
    assert sighted_at!(@settle * 3) == :done
    assert Repo.aggregate(Acquisition, :count) == 1

    assert %{"music" => %{walk_again: :now}} = pass_at!(@settle * 3, budget_seconds: 0)

    assert %{"music" => %{walk_again: :not_needed, files: [{_, {:moved, _}}]}} =
             pass_at!(@settle * 3)

    assert Repo.reload!(placed).inbox_path == "An Artist/An Album/01 - A Song.flac"
  end

  test "spec-04 §4.9 a listed change at a recorded path is left to the walk", %{music: music} do
    placed!(music, "An Artist/An Album/01.flac", a_large_track())
    filed!(music, "An Artist/An Album/01.flac", a_large_track() <> "more")

    assert %{"music" => %{walk_again: :once_settled}} = pass_at!(@settle * 2)
    assert sighted_at!(@settle * 3) == :done
    assert Repo.aggregate(Acquisition, :count) == 1
  end

  @tag :no_actor
  test "a reading is compared with the file before the transaction that records it",
       %{music: music} do
    placed = placed!(music, "An Artist/An Album/01.flac", a_large_track())
    service = an_approved_service!(["music"])
    {:ok, [work]} = StorageServices.claim(service, ["music"])
    report = read(work)

    queries = queries_during(fn -> StorageServices.report(service, work.lease, report) end)
    acquisition_read = Enum.find_index(queries, &(&1 =~ ~r/\ASELECT.*FROM "acquisitions"/s))
    attributed = Enum.find_index(queries, &(&1 =~ "set_config"))

    assert acquisition_read < attributed
    assert [%{outcome: :verified}] = Assets.verifications_of(placed.id)
  end

  test "a sample changes with the start, the middle and the end of a file", %{music: music} do
    bytes = :binary.copy(<<0>>, 8 * 1_048_576)
    size = byte_size(bytes)
    {:ok, whole} = Storage.sample_file(filed!(music, "a", bytes), size)

    for at <- [0, div(size, 2), size - 1] do
      <<before::binary-size(^at), _byte, rest::binary>> = bytes

      {:ok, sample} =
        Storage.sample_file(filed!(music, "b", <<before::binary, 1, rest::binary>>), size)

      refute sample == whole
    end
  end

  test "a file shorter than it was listed has no sample", %{music: music} do
    path = filed!(music, "a", :binary.copy(<<0>>, 4 * 1_048_576))
    assert {:error, :changed} = Storage.sample_file(path, 8 * 1_048_576)
  end
end
