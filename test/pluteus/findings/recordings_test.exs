defmodule Pluteus.Findings.RecordingsTest do
  @moduledoc "Damaged recordings by folder, what plays of each, and playing them through again."

  use Pluteus.DataCase, async: false

  import Pluteus.FindingFixtures
  import Pluteus.HeldTwiceFixtures, only: [album!: 1]
  import Pluteus.RecordingFixtures

  alias Pluteus.Catalog.Profile
  alias Pluteus.Findings
  alias Pluteus.Findings.Recordings
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Library
  alias Pluteus.Lifecycle
  alias Pluteus.Principals

  @anyone %Profile{}
  @short "recording_cut_short"
  @unwritten "recording_partly_unwritten"
  @misplaced "recording_sound_misplaced"

  setup do
    _system = Principals.system!()
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    root = %{name: "music", path: "/nowhere/music", verification_interval_seconds: 86_400}
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [root]))
    :ok
  end

  describe "the summary" do
    test "counts each kind's open findings and folders, and dates the latest" do
      album = album!("Lantern Bay")
      cut_short!(album, 1, "Tide", "music/Wren/Lantern Bay/01.flac", {1_000, 60_000})
      cut_short!(album, 2, "Ebb", "music/Wren/Lantern Bay/02.flac", {2_000, 60_000})
      last = misplaced!(album, 3, "Moor", "music/Wren/Lantern Bay/03.flac", 60_000)

      assert %{open: 3, latest_at: latest, kinds: kinds} = Recordings.summary()
      assert latest == last.finding.recorded_at

      assert kinds == %{
               @short => %{count: 2, folders: 1},
               @misplaced => %{count: 1, folders: 1}
             }
    end

    test "leaves out what is set aside or cleared", %{actor: actor} do
      album = album!("Lantern Bay")
      aside = cut_short!(album, 1, "Tide", "music/Wren/Lantern Bay/01.flac", {1_000, 60_000})
      cleared = cut_short!(album, 2, "Ebb", "music/Wren/Lantern Bay/02.flac", {2_000, 60_000})
      1 = Findings.set_aside({:findings, [aside.finding.id]}, actor.id)
      {:ok, _} = Ingest.clear_finding(cleared.finding.id, actor.id)

      assert %{open: 0, latest_at: nil, kinds: kinds} = Recordings.summary()
      assert kinds == %{}
    end

    test "counts the recordings waiting to be played for the first time" do
      heard!(lying!("music", "Wren/01.flac"), nil)
      heard!(lying!("music", "Wren/02.flac"), 5_000)
      heard!(lying!("unconfigured", "Wren/03.flac"), nil)
      lying!("music", "Wren/cover.jpg")

      assert %{unplayed: 1} = Recordings.summary()
    end
  end

  describe "folders" do
    test "come by how little plays, each with the range its recordings play" do
      near = album!("Near End")
      far = album!("Far End")
      cut_short!(near, 1, "Tide", "music/Wren/Near End/01.flac", {54_000, 60_000})
      cut_short!(far, 1, "Ebb", "music/Wren/Far End/01.flac", {30_000, 60_000})
      cut_short!(far, 2, "Moor", "music/Wren/Far End/02.flac", {600, 60_000})

      assert [
               %{count: 2, plays: {0.01, 0.5}, played_ms: {600, 30_000}, value: "Wren/Far End"},
               %{count: 1, plays: {0.9, 0.9}, value: "Wren/Near End"}
             ] = Recordings.folders(@short)
    end

    test "are those a group of findings is, by the same key" do
      album = album!("Lantern Bay")
      cut_short!(album, 1, "Tide", "music/Wren/Lantern Bay/01.flac", {1_000, 60_000})

      assert [%{key: key}] = Recordings.folders(@short)
      assert %{count: 1} = Findings.group(@short, key, @anyone)
    end

    test "with no stated length come by how long plays, and have no share" do
      album = album!("Lantern Bay")
      partly_unwritten!(album, 1, "Tide", "music/Wren/Long/01.mp3", 90_000)
      partly_unwritten!(album, 2, "Ebb", "music/Wren/Short/01.mp3", 9_000)

      assert [
               %{value: "Wren/Short", plays: nil, played_ms: {9_000, 9_000}},
               %{value: "Wren/Long", plays: nil}
             ] = Recordings.folders(@unwritten)
    end

    test "are the library or the inbox for a file in none" do
      for file <- [lying!("music", "loose.flac"), arrived!("loose.flac")],
          do: found!(@short, file, %{"decoded_ms" => 1, "stated_ms" => 2_000}, :play)

      assert [{:inbox, nil}, {:library, "music"}] ==
               @short |> Recordings.folders() |> Enum.map(&{&1.cause, &1.library}) |> Enum.sort()
    end

    test "stop at the limit asked for" do
      album = album!("Lantern Bay")

      for number <- 1..3,
          do: cut_short!(album, number, "T#{number}", "music/W/#{number}/1.flac", {1, 60_000})

      assert [_, _] = Recordings.folders(@short, limit: 2)
    end
  end

  describe "the recordings of folders" do
    test "are named as they are held, with the artist and the album" do
      album = album!("Lantern Bay")
      %{held: held} = cut_short!(album, 1, "Tide", "music/W/Bay/01.flac", {79_000, 579_000})
      credited!(held.work, :artist, "The Wrens")

      assert [row] = rows(@short)

      assert %{
               title: "Tide",
               artists: ["The Wrens"],
               album: "Lantern Bay",
               played_ms: 79_000,
               stated_ms: 579_000,
               standing: :held,
               playable?: true
             } = row

      assert row.work_id == held.work
      assert row.manifestation_id == held.manifestation
    end

    test "carry the album's artist where the recording credits none" do
      album = album!("Lantern Bay")
      credited!(album.work, :album_artist, "Various Wrens")
      cut_short!(album, 1, "Tide", "music/W/Bay/01.flac", {1_000, 60_000})

      assert [%{artists: ["Various Wrens"]}] = rows(@short)
    end

    test "carry the artist of the album's other tracks where neither it nor the album credits one",
         %{actor: actor} do
      album = album!("Lantern Bay")
      cut_short!(album, 1, "Tide", "music/W/Bay/01.flac", {1_000, 60_000})
      %{held: held, finding: finding} = cut_short!(album, 2, "Ebb", "music/W/Bay/02.flac", {2, 9})
      credited!(held.work, :artist, "The Wrens")
      1 = Findings.set_aside({:findings, [finding.id]}, actor.id)

      assert [%{title: "Tide", artists: ["The Wrens"]}] = rows(@short)
    end

    test "come by how little plays, no more of a folder than are asked for" do
      album = album!("Lantern Bay")

      for {number, plays} <- [{1, 30_000}, {2, 3_000}, {3, 9_000}],
          do: cut_short!(album, number, "T#{number}", "music/W/B/#{number}.flac", {plays, 60_000})

      assert ["T2", "T3", "T1"] == Enum.map(rows(@short), & &1.title)
      assert ["T2", "T3"] == Enum.map(rows(@short, limit: 2), & &1.title)
    end

    test "of two kinds in one folder are kept apart" do
      album = album!("Lantern Bay")
      cut_short!(album, 1, "Tide", "music/W/Bay/01.flac", {1_000, 60_000})
      misplaced!(album, 2, "Ebb", "music/W/Bay/02.flac", 60_000)

      assert ["Tide"] == Enum.map(rows(@short), & &1.title)
      assert ["Ebb"] == Enum.map(rows(@misplaced), & &1.title)
    end

    test "say which part of a file was never written" do
      album = album!("Lantern Bay")
      size = 3_000_000

      for {number, bytes, where} <- [
            {1, %{}, [:end]},
            {2, %{"data_from" => 1_000_000, "data_to" => size, "empty" => 1_000_000}, [:start]},
            {3, %{"data_to" => size, "empty" => 1_000_000}, [:within]},
            {4, %{"data_to" => 2_500_000, "empty" => 1_500_000}, [:within, :end]}
          ] do
        %{finding: finding} =
          partly_unwritten!(album, number, "T", "music/W/#{number}/1.mp3", 9_000, bytes)

        row = Enum.find(rows(@unwritten), &(&1.finding.id == finding.id))
        assert row.gaps == where, "#{inspect(bytes)} is at #{inspect(row.gaps)}"
      end
    end

    test "missing from their library are not played, and say so" do
      album = album!("Lantern Bay")
      %{held: held} = cut_short!(album, 1, "Tide", "music/W/Bay/01.flac", {1_000, 60_000})
      gone!(held.asset)

      assert [%{standing: :missing, playable?: false, title: "Tide"}] = rows(@short)
    end

    test "in the recycle bin are not played, and say so", %{actor: actor} do
      album = album!("Lantern Bay")
      %{held: held} = cut_short!(album, 1, "Tide", "music/W/Bay/01.flac", {1_000, 60_000})
      {:ok, _} = Lifecycle.recycle(held.holding, actor.id)

      assert [%{standing: :recycled, playable?: false}] = rows(@short)
    end

    test "not placed are named by their file" do
      file = lying!("music", "W/Bay/01 Tide.flac")
      found!(@short, file, %{"decoded_ms" => 1, "stated_ms" => 2_000}, :play)

      assert [
               %{
                 standing: :unplaced,
                 title: nil,
                 file: "01 Tide.flac",
                 artists: [],
                 album: nil,
                 playable?: false
               }
             ] = rows(@short)
    end

    test "on no album have none" do
      held =
        Pluteus.HeldTwiceFixtures.held!("Tide", "music_recording", "music/W/01.flac",
          bytes: "tide",
          media_class: :audio,
          format: "fmt/279"
        )

      found!(
        @short,
        Repo.get!(Acquisition, held.asset),
        %{"decoded_ms" => 9, "stated_ms" => 2_000},
        :play
      )

      assert [%{title: "Tide", album: nil, artists: [], playable?: true}] = rows(@short)
    end

    test "of which nothing plays are not offered to be played" do
      misplaced!(album!("Lantern Bay"), 1, "Tide", "music/W/Bay/01.flac", 60_000)
      assert [%{playable?: false, played_ms: 0, sound_ms: 60_000}] = rows(@misplaced)
    end
  end

  describe "playing through again" do
    test "asks for every recording of a target, and leaves out what cannot be played",
         %{actor: actor} do
      album = album!("Lantern Bay")
      here = cut_short!(album, 1, "Tide", "music/W/Bay/01.flac", {1_000, 60_000})
      missing = cut_short!(album, 2, "Ebb", "music/W/Bay/02.flac", {1_000, 60_000})
      recycled = cut_short!(album, 3, "Moor", "music/W/Bay/03.flac", {1_000, 60_000})
      gone!(missing.held.asset)
      {:ok, _} = Lifecycle.recycle(recycled.held.holding, actor.id)
      [%{key: key}] = Recordings.folders(@short)

      assert %{asked: 1, left: 2} = Recordings.play_again([{:group, @short, key}], actor.id)
      assert Repo.reload!(here.finding).cleared_by == actor.id
      assert is_nil(Repo.get!(Acquisition, here.held.asset).decoded_ms)
      assert is_nil(Repo.reload!(missing.finding).cleared_at)
      assert is_nil(Repo.reload!(recycled.finding).cleared_at)
    end

    test "is waiting until it is played, and then says how it went", %{actor: actor} do
      album = album!("Lantern Bay")
      mended = cut_short!(album, 1, "Tide", "music/W/Bay/01.flac", {1_000, 60_000})
      still = cut_short!(album, 2, "Ebb", "music/W/Bay/02.flac", {1_000, 60_000})
      assert %{waiting: 0, whole: 0, damaged: 0} = Recordings.played_again(@anyone)

      %{asked: 2} = Recordings.play_again(targets([mended, still]), actor.id)

      assert %{waiting: 2, rows: [%{title: title}, _], whole: 0} =
               Recordings.played_again(@anyone)

      assert title in ["Tide", "Ebb"]

      heard!(Repo.get!(Acquisition, mended.held.asset), 60_000)

      file = heard!(Repo.get!(Acquisition, still.held.asset), 1_000)
      found!(@short, file, %{"decoded_ms" => 1_000, "stated_ms" => 60_000}, :play)

      assert %{waiting: 0, whole: 1, damaged: 1, rows: rows} = Recordings.played_again(@anyone)
      assert %{"Ebb" => :damaged, "Tide" => :whole} == Map.new(rows, &{&1.title, &1.outcome})
    end

    test "does not call whole what was cleared and never played", %{actor: actor} do
      album = album!("Lantern Bay")
      %{finding: finding} = cut_short!(album, 1, "Tide", "music/W/B/1.flac", {1_000, 60_000})
      finding |> Ingest.Finding.clear_changeset(actor.id, DateTime.utc_now()) |> Repo.update!()

      assert %{waiting: 0, whole: 0, damaged: 0} = Recordings.played_again(@anyone)
    end

    test "older than a week is no longer told", %{actor: actor} do
      album = album!("Lantern Bay")
      %{finding: finding, held: held} = cut_short!(album, 1, "T", "music/W/B/1.flac", {1, 60_000})
      asked = DateTime.add(DateTime.utc_now(), -8, :day)
      {:ok, _} = Ingest.clear_finding(finding.id, actor.id, asked)

      assert %{waiting: 1} = Recordings.played_again(@anyone)
      heard!(Repo.get!(Acquisition, held.asset), 60_000)
      assert %{waiting: 0, whole: 0} = Recordings.played_again(@anyone)
    end
  end

  test "spec-10 §16.1 the cost does not grow with how much is damaged", %{actor: actor} do
    outstanding!(1..2, actor)
    few = costs(actor)
    outstanding!(3..30, actor)
    assert costs(actor) == few
  end

  defp outstanding!(numbers, actor) do
    for number <- numbers do
      album = album!("Album #{number}")
      folder = "music/Artist #{number}/Album #{number}"

      for track <- 1..3 do
        %{held: held} = cut_short!(album, track, "T", "#{folder}/#{track}.flac", {track, 9_000})
        credited!(held.work, :artist, "Artist #{number}-#{track}")
      end

      %{finding: asked} = cut_short!(album, 4, "T", "#{folder}/4.flac", {1, 9_000})
      {:ok, _} = Ingest.clear_finding(asked.id, actor.id)
    end
  end

  defp costs(actor) do
    keys = for %{key: key} <- Recordings.folders(@short), do: {@short, key}

    for {act, work} <- [
          summary: fn -> Recordings.summary() end,
          folders: fn -> Recordings.folders(@short) end,
          recordings: fn -> Recordings.recordings(keys, @anyone) end,
          played_again: fn -> Recordings.played_again(@anyone) end,
          play_again: fn -> Recordings.play_again([{:kind, @misplaced}], actor.id) end
        ],
        do: {act, length(queries_during(work))}
  end

  defp rows(kind, opts \\ []) do
    keys = for %{key: key} <- Recordings.folders(kind), do: {kind, key}
    keys |> Recordings.recordings(@anyone, opts) |> Map.values() |> Enum.concat()
  end

  defp targets(damaged), do: [{:findings, Enum.map(damaged, & &1.finding.id)}]

  defp gone!(asset) do
    Acquisition
    |> Repo.get!(asset)
    |> Acquisition.missing_changeset(DateTime.utc_now())
    |> Repo.update!()
  end

  defp heard!(file, decoded_ms) do
    file |> Ecto.Changeset.change(media_class: :audio, decoded_ms: decoded_ms) |> Repo.update!()
  end
end
