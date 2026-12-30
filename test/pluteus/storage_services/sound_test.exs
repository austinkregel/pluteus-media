defmodule Pluteus.StorageServices.SoundTest do
  @moduledoc "The sound a storage service sends, what is kept of it, and the analysis that reads it."

  use Pluteus.DataCase, async: false
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Analysis
  alias Pluteus.AnalysisTools
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Probe
  alias Pluteus.Library
  alias Pluteus.Library.Adopt
  alias Pluteus.Library.ReadingHours
  alias Pluteus.Principals
  alias Pluteus.Storage
  alias Pluteus.Storage.Mount
  alias Pluteus.StorageServices
  alias Pluteus.StorageServices.Arrivals
  alias Pluteus.StorageServices.Reading
  alias Pluteus.Workers.AnalyseInput
  alias Pluteus.Workers.ScheduleAnalysis

  @settle 60
  @song "An Artist/An Album/01.flac"
  @film "A Film (2001)/A Film (2001).mkv"

  setup do
    for key <- [Library, Adopt, ReadingHours, Analysis, StorageServices] do
      configured = Application.fetch_env!(:pluteus, key)
      on_exit(fn -> Application.put_env(:pluteus, key, configured) end)
    end

    _system = Principals.system!()
    music = a_root!("music")
    movies = a_root!("movies")
    configure(Library, roots: [music, movies])
    configure(Analysis, analysers: [AnalysisTools.Second])
    on_exit(fn -> File.rm_rf!(Storage.path(Arrivals.folder())) end)

    %{music: music, movies: movies}
  end

  defp configure(key, changed) do
    configured = Application.fetch_env!(:pluteus, key)
    Application.put_env(:pluteus, key, Keyword.merge(configured, changed))
  end

  defp a_root!(name) do
    path = Path.join(System.tmp_dir!(), "pluteus-#{name}-#{System.unique_integer([:positive])}")
    sentinel = Path.join(path, Mount.sentinel())
    File.mkdir_p!(Path.dirname(sentinel))
    File.write!(sentinel, "")
    on_exit(fn -> File.rm_rf!(path) end)

    %{name: name, path: path, verification_interval_seconds: 180 * 86_400}
  end

  defp placed!(root, relative, bytes) do
    path = Path.join(root.path, relative)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)

    now = DateTime.utc_now()
    Adopt.pass(now: now, settle_seconds: @settle)
    Adopt.pass(now: DateTime.add(now, @settle), settle_seconds: @settle)
    Place.place_due(inbox!())
    Normalize.normalize_due(fn _class -> nil end)

    %Acquisition{state: :placed} =
      Repo.get_by!(Acquisition, root: root.name, inbox_path: relative)
  end

  defp song!(music, opts \\ []) do
    placed!(
      music,
      opts[:at] || @song,
      media!(:flac, tags: %{"album" => "An Album"}, frequency: opts[:frequency] || 440)
    )
  end

  defp film!(movies), do: placed!(movies, @film, media!(:film))

  defp claimed!(service, now \\ DateTime.utc_now()) do
    {:ok, given} = StorageServices.claim(service, service.roots, now)
    given
  end

  defp arriving?(work), do: Storage.exists?(Arrivals.arriving(work.lease))

  describe "what is given" do
    test "spec-11 §8.19 sound is given once no digest is due, one file at a time, music before films",
         %{music: music, movies: movies} do
      film = film!(movies)
      song = song!(music)
      StorageServices.want_only([film.id, song.id])
      :ok = StorageServices.ask(film.id)
      service = an_approved_service!(["music", "movies"])

      assert [%{kind: :digest, send: nil} = checked] = claimed!(service)
      :recorded = StorageServices.report(service, checked.lease, read(checked))

      assert [%{kind: :audio, send: "file", path: @song} = first] = claimed!(service)
      assert first.asset_id == song.id
      assert [%{kind: :audio, send: "matroska", path: @film} = second] = claimed!(service)
      assert second.asset_id == film.id
      assert claimed!(service) == []
    end

    test "spec-11 §8.20 no sound is given while the arrivals are full", %{music: music} do
      first = song!(music)
      second = song!(music, at: "An Artist/An Album/02.flac", frequency: 600)
      StorageServices.want_only([first.id, second.id])
      service = an_approved_service!(["music"])
      [work] = claimed!(service)
      :recorded = send_sound(service, work, sound_of(work))

      configure(StorageServices, arrivals_bytes: 1)
      assert claimed!(service) == []

      StorageServices.want_only([second.id])
      assert [%{asset_id: id}] = claimed!(service)
      assert id == second.id
    end

    test "a video in MP4 is sent in MP4, one QuickTime made in MOV, and any other in Matroska" do
      for {name, brand, container} <- [
            {"mov,mp4,m4a,3gp,3g2,mj2", "isom", "mp4"},
            {"mov,mp4,m4a,3gp,3g2,mj2", "qt  ", "mov"},
            {"avi", nil, "matroska"}
          ] do
        probe = %{"format" => %{"format_name" => name, "tags" => %{"major_brand" => brand}}}
        file = %Acquisition{media_class: :video, probe: probe}
        assert StorageServices.Sound.sent_in(file) == container
      end
    end
  end

  describe "what is kept" do
    setup %{music: music, movies: movies} do
      song = song!(music)
      film = film!(movies)
      StorageServices.want_only([song.id, film.id])
      service = an_approved_service!(["music", "movies"])
      [of_song] = claimed!(service)
      [of_film] = claimed!(service)
      %{song: song, film: film, service: service, of_song: of_song, of_film: of_film}
    end

    test "spec-11 §8.21 a file sent whole is kept as it is, and is not given again",
         %{song: song, service: service, of_song: work} do
      assert StorageServices.sound(song.id) == nil
      assert send_sound(service, work, sound_of(work)) == :recorded

      assert Storage.read(StorageServices.sound(song.id)) == File.read!(path_of(work))
      refute arriving?(work)

      assert claimed!(service, DateTime.add(DateTime.utc_now(), 2, :day))
             |> Enum.all?(&(&1.asset_id != song.id))

      assert StorageServices.unread(20).count == 0
    end

    test "spec-11 §8.21 a film's tracks are kept without its picture",
         %{film: film, service: service, of_film: work} do
      assert send_sound(service, work, sound_of(work)) == :recorded

      {:ok, %{"streams" => streams}} = Probe.probe(StorageServices.sound(film.id))
      assert Enum.map(streams, & &1["codec_name"]) == ["flac", "aac"]
    end

    test "spec-11 §8.21 what is not the file's sound is not kept",
         %{song: song, film: film, service: service} = given do
      %{of_song: of_song, of_film: of_film} = given
      altered = :binary.copy(<<0>>, of_song.size)

      assert send_sound(service, of_song, altered) == {:not_recorded, :another_sound}
      assert send_sound(service, of_film, media!(:flac)) == {:not_recorded, :another_sound}

      for {asset, work} <- [{song, of_song}, {film, of_film}] do
        assert StorageServices.sound(asset.id) == nil
        refute arriving?(work)
      end

      assert %{count: 2, latest: latest} = StorageServices.unread(20)
      assert Enum.all?(latest, &(&1.kind == :audio and &1.outcome == :another_sound))
    end

    test "spec-11 §8.21 less than was reported is not kept", %{service: service, of_song: work} do
      :ok = StorageServices.take_part(service, work.lease, 0, "fLaC")
      said = %{size: work.size, mtime: work.mtime, sent: work.size}

      assert StorageServices.report(service, work.lease, {:sent, said}) ==
               {:not_recorded, :another_sound}
    end

    test "spec-11 §8.21 the sound of a file that has changed here since is not kept",
         %{song: song, service: service, of_song: work} do
      File.touch!(path_of(work), song.mtime + 5)

      assert send_sound(service, work, sound_of(work)) == {:not_recorded, :replaced}
      assert StorageServices.sound(song.id) == nil
      refute arriving?(work)
    end

    test "sound that could not be copied says why", %{service: service, of_film: work} do
      said = "No wav codec tag found for codec pcm_dvd"
      assert StorageServices.report(service, work.lease, {:unsendable, said}) == :recorded

      assert %{latest: [%{kind: :audio, outcome: :unsendable, error: ^said}]} =
               StorageServices.unread(20)
    end

    test "spec-11 §8.22 a part sent again replaces what followed it, and one past the end is refused",
         %{service: service, of_song: work} do
      <<first::binary-size(100), rest::binary>> = sound_of(work)

      assert StorageServices.take_part(service, work.lease, 1, first) == {:error, :out_of_place}
      assert StorageServices.take_part(service, work.lease, 0, first <> "spoilt") == :ok
      assert StorageServices.take_part(service, work.lease, 100, rest) == :ok
      assert StorageServices.take_part(service, work.lease, 100, rest) == :ok

      said = %{size: work.size, mtime: work.mtime, sent: work.size}
      assert StorageServices.report(service, work.lease, {:sent, said}) == :recorded
    end

    test "spec-11 §8.22 no more is taken than the file could hold",
         %{service: service, of_song: work} do
      beyond = work.size + 16 * 1024 * 1024
      assert StorageServices.take_part(service, work.lease, beyond, "x") == {:error, :too_long}
    end

    test "spec-11 §8.11 a part under a lease of another service, or of a digest, is refused",
         %{song: song, service: service, of_song: work} do
      other = an_approved_service!(["music"])
      assert StorageServices.take_part(other, work.lease, 0, "x") == {:error, :lease_not_held}

      :ok = StorageServices.ask(song.id)
      [digest] = claimed!(other)
      assert digest.kind == :digest
      assert StorageServices.take_part(other, digest.lease, 0, "x") == {:error, :lease_not_held}

      assert {:error, :another_kind} =
               StorageServices.report(other, digest.lease, {:unsendable, "x"})

      assert {:error, :another_kind} = StorageServices.report(service, work.lease, read(work))
      assert StorageServices.report(other, digest.lease, read(digest)) == :recorded
      assert Repo.exists?(from r in Reading, where: r.asset_id == ^song.id and r.kind == :audio)
    end
  end

  test "spec-11 §8.23 sound no longer wanted is removed, and so is what nothing accounts for",
       %{music: music} do
    song = song!(music)
    StorageServices.want_only([song.id])
    service = an_approved_service!(["music"])
    [work] = claimed!(service)
    :recorded = send_sound(service, work, sound_of(work))

    abandoned = Arrivals.arriving(Ecto.UUID.generate())
    recent = Arrivals.arriving(Ecto.UUID.generate())
    for location <- [abandoned, recent], do: Storage.put(location, "x")
    File.touch!(Storage.path(abandoned), System.os_time(:second) - 7_200)

    StorageServices.want_only([song.id])
    assert Storage.exists?(StorageServices.sound(song.id))
    refute Storage.exists?(abandoned)
    assert Storage.exists?(recent)

    StorageServices.want_only([])
    assert StorageServices.sound(song.id) == nil
    refute Storage.exists?(Arrivals.location(song.id))
    refute Repo.exists?(Reading)
  end

  describe "analysis" do
    test "spec-04 §5.4 a library file is analysed from its sound once that has arrived, at any hour",
         %{music: music} do
      song = song!(music)
      now = Time.from_erl!(elem(:calendar.local_time(), 1))
      configure(ReadingHours, from: Time.add(now, 7_200), until: Time.add(now, 10_800))

      assert :ok = perform_job(ScheduleAnalysis, %{})
      assert all_enqueued(worker: AnalyseInput) == []

      service = an_approved_service!(["music"])
      assert [%{kind: :audio, asset_id: id} = work] = claimed!(service)
      assert id == song.id
      :recorded = send_sound(service, work, sound_of(work))

      for _again <- 1..2, do: assert(:ok = perform_job(ScheduleAnalysis, %{}))
      assert [%{args: args}] = all_enqueued(worker: AnalyseInput)

      File.rm!(path_of(work))
      assert :ok = perform_job(AnalyseInput, args)
      assert Analysis.due("second-tool", "1") == []

      assert :ok = perform_job(ScheduleAnalysis, %{})
      refute Storage.exists?(Arrivals.location(song.id))
      refute Repo.exists?(Reading)
    end

    test "an analysis queued for sound that is gone is cancelled", %{music: music} do
      song!(music)
      [input] = Analysis.inputs()

      args = %{
        analyser: Atom.to_string(AnalysisTools.Second),
        tools: %{"second-tool" => "1"},
        input_id: input.input_id
      }

      assert {:cancel, :sound_not_arrived} = perform_job(AnalyseInput, args)
    end

    test "nothing is forgotten while an analyser cannot say what it runs", %{music: music} do
      song = song!(music)
      StorageServices.want_only([song.id])
      configure(Analysis, analysers: [AnalysisTools.Away])

      assert {:error, {:analysers_unavailable, _}} = perform_job(ScheduleAnalysis, %{})
      assert Repo.exists?(Reading)
    end

    test "spec-04 §8.3 a film's track is asked for by its place among the tracks sent",
         %{movies: movies} do
      film = film!(movies)
      master = Normalize.master_of(film.digital_item_id, nil)

      indexes =
        for input <- Analysis.inputs(),
            do: Analysis.request(master, "arrivals/a", input, ["second-tool"]).stream_index

      assert Enum.sort(indexes) == [0, 1]
    end
  end
end
