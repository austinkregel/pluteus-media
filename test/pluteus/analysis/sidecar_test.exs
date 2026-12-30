defmodule Pluteus.Analysis.SidecarTest do
  @moduledoc "The analysing sidecar, over its real HTTP interface."

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Analysis
  alias Pluteus.Analysis.Sidecar
  alias Pluteus.Annotations
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals
  alias Pluteus.Storage
  alias Pluteus.StorageFixtures

  @t0 ~U[2026-09-18 12:00:00.000000Z]

  setup do
    _system = Principals.system!()
    %{inbox: inbox!()}
  end

  test "it describes itself without analysing anything" do
    assert {:ok,
            %{
              schema_version: 2,
              tools: [
                %{name: "pluteus-native", version: level_and_spectrum},
                %{name: "pluteus-sidecar", version: musical}
              ]
            }} = Sidecar.describe()

    assert level_and_spectrum =~ "numpy"
    assert musical =~ "librosa"
  end

  test "it measures the key, the rhythm and the fingerprint by name" do
    m = measured!("a.flac", media!(:flac, duration: 5), "pluteus-sidecar")

    assert strongest(m, "cqt_chroma_") == "cqt_chroma_a"
    assert m["key_pitch_class"] in 0..11
    assert m["key_mode_major"] in [0, 1]
    assert is_number(m["tempo_bpm"])
    assert is_integer(m["beat_count"])
    assert is_binary(m["acoustic_fingerprint"]) and m["acoustic_fingerprint"] != ""
    assert_in_delta m["fingerprint_duration_s"], 5.0, 0.1
  end

  test "a 440 Hz tone at an eighth of full scale is measured as one" do
    m = measured!("a.flac", media!(:flac, duration: 3), "pluteus-native")

    assert_in_delta m["rms_dbfs"], 20 * :math.log10(0.125 / :math.sqrt(2)), 0.1
    assert_in_delta m["peak_dbfs"], 20 * :math.log10(0.125), 0.1
    assert_in_delta m["loudness_lufs"], -21.76, 0.5
    assert_in_delta m["spectral_centroid_hz"], 440, 40
    assert strongest(m, "chroma_") == "chroma_a"
    assert Enum.count(m, fn {name, _} -> String.starts_with?(name, "mel_") end) == 40
    assert Enum.count(m, fn {name, _} -> String.starts_with?(name, "mfcc_") end) == 13
    assert Enum.all?(m, fn {_name, value} -> is_number(value) end)
  end

  test "loudness agrees with ffmpeg's EBU R128 meter where K-weighting matters" do
    location =
      StorageFixtures.stored!("high.flac", media!(:flac, frequency: 5_000, duration: 3))

    m = measured!(location, "pluteus-native")

    assert_in_delta m["loudness_lufs"], ebur128(location), 0.2
    assert m["loudness_lufs"] - m["rms_dbfs"] > 3.0
  end

  test "gated loudness of bursts agrees with ffmpeg's EBU R128 meter" do
    location = StorageFixtures.stored!("bursts.flac", media!(:bursts))

    assert_in_delta measured!(location, "pluteus-native")["loudness_lufs"],
                    ebur128(location),
                    0.2
  end

  test "silence has neither a level nor a loudness" do
    m =
      measured!("silence.flac", media!(:flac, frequency: 0, duration: 5), "pluteus-native")

    for undefined <- ~w(rms_dbfs peak_dbfs loudness_lufs), do: refute(Map.has_key?(m, undefined))
  end

  test "it answers for the tools it was asked for and no other" do
    location = StorageFixtures.stored!("a.flac", media!(:flac, duration: 3))

    for asked <- [["pluteus-native"], ["pluteus-sidecar"], ["pluteus-native", "pluteus-sidecar"]] do
      assert {:ok, %{"tools" => tools}} = Sidecar.analyse(whole(Storage.path(location), asked))
      assert tools |> Map.keys() |> Enum.sort() == asked
    end
  end

  test "a tool it does not run is refused as a permanent failure" do
    location = StorageFixtures.stored!("a.flac", media!(:flac))

    assert {:error, :permanent, {422, %{"detail" => %{"refused" => refused}}}} =
             Sidecar.analyse(whole(Storage.path(location), ["another-tool"]))

    assert refused =~ "another-tool"
  end

  test "a path outside its storage roots is refused as a permanent failure" do
    assert {:error, :permanent, {422, %{"detail" => %{"refused" => _}}}} =
             Sidecar.analyse(whole("/etc/passwd", ["pluteus-sidecar"]))
  end

  test "bytes that do not decode are a permanent failure" do
    location = StorageFixtures.stored!("noise.flac", undecodable(500))

    for tool <- ["pluteus-native", "pluteus-sidecar"] do
      assert {:error, :permanent, {422, %{"detail" => %{"undecodable" => _}}}} =
               Sidecar.analyse(whole(Storage.path(location), [tool]))
    end
  end

  test "silence is measured with no key" do
    measured =
      measured!("silence.flac", media!(:flac, frequency: 0, duration: 5), "pluteus-sidecar")

    assert measured["cqt_chroma_a"] == 0.0
    assert is_binary(measured["acoustic_fingerprint"])

    for undefined <- ~w(key_pitch_class key_mode_major key_correlation) do
      refute Map.has_key?(measured, undefined)
    end
  end

  test "§8.3 a recording longer than the pieces it is read in is measured whole" do
    location = StorageFixtures.stored!("long.flac", media!(:flac, duration: 640))

    musical = measured!(location, "pluteus-sidecar")

    assert_in_delta musical["fingerprint_duration_s"], 640.0, 0.1
    assert musical["key_pitch_class"] in 0..11
    assert strongest(musical, "cqt_chroma_") == "cqt_chroma_a"

    long = measured!(location, "pluteus-native")
    short = measured!("short.flac", media!(:flac, duration: 20), "pluteus-native")

    assert_in_delta long["loudness_lufs"], ebur128(location), 0.2
    assert Enum.sort(Map.keys(long)) == Enum.sort(Map.keys(short))
    assert_in_delta long["spectral_centroid_hz"], short["spectral_centroid_hz"], 1.0
    assert_in_delta long["rms_dbfs"], short["rms_dbfs"], 0.01
  end

  test "sound too short to fingerprint is unmeasured in fpcalc's words, its level still measured" do
    location = StorageFixtures.stored!("second.flac", media!(:flac, duration: 1))

    assert {:ok, %{"tools" => tools}} =
             Sidecar.analyse(whole(Storage.path(location), ["pluteus-native", "pluteus-sidecar"]))

    assert %{"measurements" => %{"rms_dbfs" => _}} = tools["pluteus-native"]

    assert tools["pluteus-sidecar"] == %{
             "unmeasured" => %{"unfingerprintable" => "ERROR: Empty fingerprint\n"}
           }
  end

  describe "22. The native and sidecar tools' measurements of one input both stand" do
    test "each names its own tool and version", %{inbox: inbox} do
      ingest!(inbox, %{"a.flac" => media!(:flac, duration: 3)})
      [input] = Analysis.inputs()
      {:ok, %{tools: tools}} = Analysis.describe(Sidecar)
      {:ok, _outcomes} = Analysis.analyse(Sidecar, input, tools)

      provenance =
        input.input_id
        |> Annotations.current_on()
        |> Enum.filter(&(&1.body_type == "measurements"))
        |> Enum.map(&Annotations.present(&1.id).provenance)
        |> Enum.map(&{&1.tool, &1.version})
        |> Enum.sort()

      assert provenance == Enum.map(tools, &{&1.name, &1.version})
    end
  end

  describe "31. The sidecar holds no database credentials and cannot write to storage" do
    setup do
      %{service: sidecar_service(File.read!(Path.expand("../../../docker-compose.yml", __DIR__)))}
    end

    test "it is given nothing that names or reaches the database", %{service: service} do
      for secret <- ~w(DATABASE POSTGRES PGPASSWORD PGUSER password db:5432) do
        refute service =~ secret
      end

      assert service =~ ~r/networks:\n\s+- analysis\n/
      refute service =~ ~r/-\s+default/
    end

    test "its network routes nowhere beyond the containers on it" do
      compose = File.read!(Path.expand("../../../docker-compose.yml", __DIR__))

      assert compose =~ ~r/\n  analysis:\n(?:\s+#.*\n)*\s+internal: true\n/
    end

    test "every storage mount is read-only and its own filesystem is too", %{service: service} do
      mounts = Regex.scan(~r/^\s+- (\.\/[^\n]+)$/m, service) |> Enum.map(&List.last/1)

      assert [_ | _] = mounts
      assert Enum.all?(mounts, &String.ends_with?(&1, ":ro"))
      assert service =~ "read_only: true"
    end
  end

  defp whole(path, tools),
    do: %{path: path, tools: tools, stream_index: nil, start_ms: nil, end_ms: nil}

  defp measured!(name, bytes, tool), do: name |> StorageFixtures.stored!(bytes) |> measured!(tool)

  defp measured!(location, tool) do
    assert {:ok, %{"tools" => %{^tool => %{"measurements" => measured}}}} =
             Sidecar.analyse(whole(Storage.path(location), [tool]))

    measured
  end

  defp strongest(measured, prefix) do
    measured
    |> Enum.filter(fn {name, _} -> String.starts_with?(name, prefix) end)
    |> Enum.max_by(&elem(&1, 1))
    |> elem(0)
  end

  defp ebur128(location) do
    {output, 0} =
      System.cmd(
        "ffmpeg",
        ["-nostdin", "-i", Storage.path(location), "-af", "ebur128", "-f", "null", "-"],
        stderr_to_stdout: true
      )

    [_, integrated] = Regex.run(~r/Integrated loudness:\s+I:\s+(-?[0-9.]+) LUFS/, output)
    String.to_float(integrated)
  end

  defp sidecar_service(compose) do
    [_, block] = Regex.run(~r/\n  sidecar:\n((?:    .*\n|\s*\n)+)/, compose)
    block
  end

  defp ingest!(inbox, files) do
    for {path, bytes} <- files, do: drop!(inbox, path, bytes)
    ids = inbox |> acquire_settled!(@t0) |> acquired()
    Place.place_due(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    ids
    |> Enum.map(&Ingest.get_acquisition!/1)
    |> Enum.map(&Repo.get!(DigitalItem, &1.digital_item_id))
  end
end
