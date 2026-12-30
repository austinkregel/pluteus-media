defmodule Pluteus.AnalysisTest do
  @moduledoc "Analysis of ingested inputs: what is run over, derivations and failures."

  use Pluteus.DataCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures

  alias Pluteus.Analysis
  alias Pluteus.AnalysisTools
  alias Pluteus.Annotations
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Jobs
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Representation.Absence
  alias Pluteus.StorageFixtures
  alias Pluteus.Workers.AnalyseInput
  alias Pluteus.Workers.ScheduleAnalysis

  @t0 ~U[2026-09-18 12:00:00.000000Z]

  setup do
    _system = Principals.system!()
    %{inbox: inbox!()}
  end

  describe "§8.3 A request names the tools to run over its input" do
    test "tools run together each keep what they measured", %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()
      {:ok, %{tools: tools}} = Analysis.describe(AnalysisTools.Pair)

      assert {:ok, %{"left-tool" => {:ok, left}, "right-tool" => {:ok, right}}} =
               Analysis.analyse(AnalysisTools.Pair, input, tools)

      assert left.id != right.id
      assert measured_by(input) == ["left-tool", "right-tool"]
      assert Analysis.due(tools) == []
    end

    test "a tool that cannot measure an input leaves what the other measured",
         %{inbox: inbox} do
      Process.put(:unmeasured_tool, "right-tool")
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()
      {:ok, %{tools: tools}} = Analysis.describe(AnalysisTools.Pair)

      assert {:ok, %{"left-tool" => {:ok, _}, "right-tool" => :failed}} =
               Analysis.analyse(AnalysisTools.Pair, input, tools)

      assert measured_by(input) == ["left-tool"]

      assert [%{kind: "analysis_failed", permanent: true, detail: detail}] =
               Ingest.open_findings()

      assert detail == %{"output" => "ERROR: Empty fingerprint\n"}
      assert Analysis.due(tools) == []
    end

    test "only the tools an input is due for are run over it", %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()
      {:ok, %{tools: tools}} = Analysis.describe(AnalysisTools.Pair)
      {:ok, _} = Analysis.analyse(AnalysisTools.Pair, input, tools)
      assert_received {:asked_for, ["left-tool", "right-tool"]}

      Process.put(:left_tool_version, "2")
      {:ok, %{tools: tools}} = Analysis.describe(AnalysisTools.Pair)

      assert [{^input, [%{name: "left-tool", version: "2"}] = due}] = Analysis.due(tools)

      args = %{
        analyser: Atom.to_string(AnalysisTools.Pair),
        tools: Map.new(due, &{&1.name, &1.version}),
        input_id: input.input_id
      }

      assert :ok = perform_job(AnalyseInput, args)
      assert_received {:asked_for, ["left-tool"]}
      assert Analysis.due(tools) == []
    end

    test "a job for a version its tool no longer has is cancelled", %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()

      args = %{
        analyser: Atom.to_string(AnalysisTools.Pair),
        tools: %{"left-tool" => "0", "right-tool" => "1"},
        input_id: input.input_id
      }

      assert {:cancel, :tool_version_changed} = perform_job(AnalyseInput, args)
      refute_received {:asked_for, _tools}
    end
  end

  describe "§8.1 An input found by its identifier is the one the whole list holds" do
    test "for a recording, a film's streams, a release in one file and a reading in parts",
         %{inbox: inbox} do
      reading = %{
        "genre" => "Audiobook",
        "album" => "A Wizard of Earthsea",
        "artist" => "Ursula K. Le Guin"
      }

      ingest!(inbox, %{
        "a.flac" => media!(:flac),
        "movies/Stalker.mkv" => media!(:film),
        "KoB/album.flac" => media!(:flac, duration: 6),
        "KoB/album.cue" => """
        FILE "album.flac" WAVE
          TRACK 01 AUDIO
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            INDEX 01 00:03:00
        """,
        "Earthsea/1.flac" => media!(:flac, tags: Map.put(reading, "track", "1/2")),
        "Earthsea/2.flac" => media!(:flac, tags: Map.put(reading, "track", "2/2"))
      })

      inputs = Analysis.inputs()

      assert Enum.any?(inputs, & &1.stream)
      assert Enum.any?(inputs, & &1.end_ms)
      assert Enum.any?(inputs, & &1.part_sequence)
      for input <- inputs, do: assert(Analysis.input(input.input_id) == input)
      assert Analysis.input(Ecto.UUID.generate()) == nil
    end
  end

  describe "21. Analysis runs over the right input, reads the master, and records which" do
    test "a single-stream file is analysed as its manifestation", %{inbox: inbox} do
      [track] = ingest!(inbox, %{"a.flac" => media!(:flac)})

      assert [%{input_id: input_id, stream: nil}] = Analysis.inputs()
      assert input_id == manifestation_of(track)
    end

    test "a purged holding is no longer an input, though its acquisition stays placed",
         %{inbox: inbox} do
      [gone, kept] =
        ingest!(inbox, %{"a.flac" => media!(:flac), "b.flac" => media!(:flac, frequency: 600)})

      {:ok, recycling} = Lifecycle.recycle(gone.digital_item_id, Principals.system!().id)
      {:ok, _purged} = Lifecycle.purge(recycling, DateTime.utc_now())

      assert %{state: :placed} = Ingest.get_acquisition!(gone.id)
      assert [%{input_id: input_id}] = Analysis.inputs()
      assert input_id == manifestation_of(kept)
      assert :ok = perform_job(ScheduleAnalysis, %{})
    end

    test "a container is analysed per audio stream, never as a whole", %{inbox: inbox} do
      [film] = ingest!(inbox, %{"movies/Stalker.mkv" => media!(:film)})
      addresses = film |> manifestation_of() |> Catalog.addresses_of()

      inputs = Analysis.inputs()

      assert [_, _] = inputs
      refute Enum.any?(inputs, &(&1.input_id == manifestation_of(film)))

      for input <- inputs do
        address = Enum.find(addresses, &(&1.id == input.input_id))
        assert address.stream_kind == :audio
      end
    end

    test "a track of a release in one file is analysed over its extent", %{inbox: inbox} do
      ingest!(inbox, %{
        "KoB/album.flac" => media!(:flac, duration: 6),
        "KoB/album.cue" => """
        FILE "album.flac" WAVE
          TRACK 01 AUDIO
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            INDEX 01 00:03:00
        """
      })

      assert [%{start_ms: 0, end_ms: 3_000}, %{start_ms: 3_000, end_ms: 6_000}] =
               Enum.sort_by(Analysis.inputs(), & &1.start_ms)
    end

    test "a track of a release in one file put in the recycle bin is no longer an input",
         %{inbox: inbox} do
      ingest!(inbox, %{
        "KoB/album.flac" => media!(:flac, duration: 6),
        "KoB/album.cue" => """
        FILE "album.flac" WAVE
          TRACK 01 AUDIO
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            INDEX 01 00:03:00
        """
      })

      [first, second] = Enum.sort_by(Analysis.inputs(), & &1.start_ms)
      {:ok, _recycling} = Lifecycle.recycle(second.input_id, Principals.system!().id)

      assert [%{input_id: kept}] = Analysis.inputs()
      assert kept == first.input_id
    end

    test "the derivation names its input and the master it read", %{inbox: inbox} do
      [track] = ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()
      {:ok, %{tools: tools}} = Analysis.describe(AnalysisTools.Second)

      {:ok, %{"second-tool" => {:ok, derivation}}} =
        Analysis.analyse(AnalysisTools.Second, input, tools)

      assert derivation.input_id == manifestation_of(track)
      assert derivation.parameters["asset"] == Normalize.master_of(track.digital_item_id).id
    end

    test "a stream is found by what it is in a master that orders streams otherwise",
         %{inbox: inbox} do
      [film] = ingest!(inbox, %{"movies/Stalker.mkv" => media!(:film)})
      remuxed = StorageFixtures.stored!("movies/remuxed.mkv", media!(:film_remuxed))
      master = %Asset{location: remuxed}

      commentary =
        Enum.find(Analysis.inputs(), &("comment" in &1.stream.stream_disposition))

      russian = Enum.find(Analysis.inputs(), &(&1.stream.stream_language == "rus"))

      original = Repo.get!(Asset, film.id)

      assert stream_asked_for(master, commentary) == 0
      assert stream_asked_for(master, russian) == 1
      assert stream_asked_for(original, russian) == 1
      assert stream_asked_for(original, commentary) == 2
    end

    test "a stream after one that carries no content keeps its index in the file" do
      probe = %{
        "streams" => [
          %{"codec_type" => "data", "codec_name" => "bin_data", "disposition" => %{}},
          %{"codec_type" => "video", "codec_name" => "h264", "disposition" => %{}},
          %{
            "codec_type" => "audio",
            "codec_name" => "flac",
            "channels" => 2,
            "tags" => %{"language" => "rus"},
            "disposition" => %{"default" => 1}
          }
        ]
      }

      russian = %{
        selector_type: :track,
        stream_kind: :audio,
        stream_language: "rus",
        stream_disposition: [],
        stream_channels: 2,
        stream_ordinal: 1
      }

      assert Analysis.stream_index_in(probe, russian) == 2
      assert Analysis.stream_index_in(probe, %{russian | stream_language: "eng"}) == nil
    end
  end

  describe "22. Two tools' measurements of one input both stand" do
    test "tools of two analysers each keep their own derivation", %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()

      for analyser <- [AnalysisTools.Pair, AnalysisTools.Second] do
        {:ok, %{tools: tools}} = Analysis.describe(analyser)
        {:ok, _} = Analysis.analyse(analyser, input, tools)
      end

      assert measured_by(input) == ["left-tool", "right-tool", "second-tool"]
    end
  end

  describe "23. A positional vector or an unknown schema version is refused" do
    test "each is recorded as a finding and nothing is annotated", %{inbox: inbox} do
      [track] = ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()

      for analyser <- [
            AnalysisTools.Positional,
            AnalysisTools.UnknownSchema,
            AnalysisTools.Silent
          ] do
        {:ok, %{tools: [%{name: name}] = tools}} = Analysis.describe(analyser)
        assert {:ok, %{^name => :refused}} = Analysis.analyse(analyser, input, tools)
      end

      assert [
               %{kind: "response_refused"},
               %{kind: "response_refused"},
               %{kind: "response_refused"}
             ] = Enum.filter(Ingest.open_findings(), &(&1.input_id == input.input_id))

      refute Enum.any?(
               Annotations.current_on(manifestation_of(track)),
               &(&1.body_type == "measurements")
             )
    end
  end

  describe "24. A new tool version makes earlier inputs due before any runs at it" do
    test "everything analysed at version 1 is due at version 2", %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac), "b.flac" => media!(:flac, frequency: 600)})

      {:ok, %{tools: v1}} = Analysis.describe(AnalysisTools.Second)

      for input <- Analysis.due("second-tool", "1"),
          do: {:ok, _} = Analysis.analyse(AnalysisTools.Second, input, v1)

      assert Analysis.due("second-tool", "1") == []

      Process.put(:second_tool_version, "2")
      {:ok, _v2} = Analysis.describe(AnalysisTools.Second)

      assert [_, _] = Analysis.due("second-tool", "2")
    end
  end

  describe "25 and 26. Failures are recorded against the input, tool and version" do
    test "a permanent failure is excluded until cleared or the version changes",
         %{inbox: inbox, actor: actor} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()
      {:ok, %{tools: tools}} = Analysis.describe(AnalysisTools.Undecodable)

      assert {:ok, %{"strict-tool" => :failed}} =
               Analysis.analyse(AnalysisTools.Undecodable, input, tools)

      [finding] = Ingest.open_findings()
      assert finding.input_id == input.input_id
      assert finding.permanent
      assert Repo.get!(Pluteus.Annotations.ToolVersion, finding.tool_version_id).version == "1"
      assert Analysis.due("strict-tool", "1") == []

      Process.put(:strict_tool_version, "2")
      {:ok, _} = Analysis.describe(AnalysisTools.Undecodable)
      assert [_] = Analysis.due("strict-tool", "2")

      {:ok, _} = Ingest.clear_finding(finding.id, actor.id)
      assert [_] = Analysis.due("strict-tool", "1")
    end

    test "spec-10 §5.2 a measurement the tool ran for and left undefined is recorded too",
         %{inbox: inbox, actor: actor} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()
      {:ok, %{tools: tools}} = Analysis.describe(AnalysisTools.Undefined)

      assert {:ok, %{"pluteus-native" => {:ok, _derivation}}} =
               Analysis.analyse(AnalysisTools.Undefined, input, tools)

      measured = Annotations.current_bodies([input.input_id], "measurements")[input.input_id]
      assert Map.has_key?(measured, "spectral_centroid")
      refute Map.has_key?(measured, "loudness_lufs")

      [finding] = Ingest.open_findings()
      assert finding.kind == "measurement_undefined"
      assert finding.input_id == input.input_id
      assert finding.detail["field"] == "loudness"

      assert finding.permanent

      assert Analysis.due("pluteus-native", "undefined-case") == []

      {:ok, _} = Ingest.clear_finding(finding.id, actor.id)
      assert Analysis.due("pluteus-native", "undefined-case") == []
    end

    test "a field left undefined does not fail the ones the same tool answered",
         %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()
      {:ok, %{tools: tools}} = Analysis.describe(AnalysisTools.Undefined)

      {:ok, _} = Analysis.analyse(AnalysisTools.Undefined, input, tools)

      evidence = Absence.for_one(input.input_id)

      assert Absence.state(evidence, "loudness", :not_yet_examined) == :attempted_failed
    end

    test "a tool that raises raises out of the job on every attempt, and is no finding",
         %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()

      args = %{
        analyser: Atom.to_string(AnalysisTools.Raising),
        tools: %{"raising-tool" => "1"},
        input_id: input.input_id
      }

      for attempt <- [1, 4] do
        assert_raise RuntimeError, "the tool fell over", fn ->
          perform_job(AnalyseInput, args, attempt: attempt)
        end
      end

      assert Ingest.open_findings() == []
    end

    test "a transient failure is retried, and its exhaustion recorded", %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac)})
      [input] = Analysis.inputs()

      args = %{
        analyser: Atom.to_string(AnalysisTools.Unavailable),
        tools: %{"flaky-tool" => "1"},
        input_id: input.input_id
      }

      assert {:error, :timeout} = perform_job(AnalyseInput, args, attempt: 1)
      assert Ingest.open_findings() == []

      assert {:error, :timeout} = perform_job(AnalyseInput, args, attempt: 4)

      assert [%{kind: "transient_failure_exhausted", permanent: false}] = Ingest.open_findings()
    end
  end

  describe "27. Emptying the job queue loses no work" do
    test "the schedule finds the same work again from recorded state", %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac), "b.flac" => media!(:flac, frequency: 600)})

      :ok = perform_job(ScheduleAnalysis, %{})
      queued = queued_analyses()

      Jobs.Repo.delete_all("oban_jobs")

      :ok = perform_job(ScheduleAnalysis, %{})

      assert queued_analyses() == queued
      assert length(queued) == 2 * length(Analysis.analysers())
    end

    test "every ingest stage finds unfinished work without a job", %{inbox: inbox} do
      drop!(inbox, "a.flac", media!(:flac))
      Jobs.Repo.delete_all("oban_jobs")
      acquire_settled!(inbox, @t0)
      Jobs.Repo.delete_all("oban_jobs")

      assert [{_, :placed}] = Place.place_due(inbox)
      Jobs.Repo.delete_all("oban_jobs")
      assert [{_, :adopted}] = Normalize.normalize_due(fn _ -> nil end)
    end
  end

  defp ingest!(inbox, files) do
    for {path, bytes} <- files, do: drop!(inbox, path, bytes)
    ids = inbox |> acquire_settled!(@t0) |> acquired()
    Place.place_due(inbox)
    Normalize.normalize_due(fn _class -> nil end)
    ids |> Enum.map(&Ingest.get_acquisition!/1) |> Enum.sort_by(& &1.inbox_path)
  end

  defp measured_by(input) do
    input.input_id
    |> Annotations.current_on()
    |> Enum.filter(&(&1.body_type == "measurements"))
    |> Enum.map(&Annotations.present(&1.id).provenance.tool)
    |> Enum.sort()
  end

  defp stream_asked_for(master, input),
    do: Analysis.request(master, master.location, input, ["second-tool"]).stream_index

  defp queued_analyses do
    all_enqueued(worker: AnalyseInput)
    |> Enum.map(&{&1.args["analyser"], &1.args["tools"], &1.args["input_id"]})
    |> Enum.sort()
  end

  defp manifestation_of(acquisition),
    do: Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
end
