defmodule Pluteus.Presentation.TextTrackTest do
  @moduledoc """
  [spec-10] §11.5: a video's subtitle tracks, and a subtitle file held beside one, as
  WebVTT.
  """

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Generate
  alias Pluteus.Principals
  alias Pluteus.Storage

  @profile "text-track"

  @ass """
  [Script Info]
  ScriptType: v4.00+
  PlayResX: 1000
  PlayResY: 500

  [V4+ Styles]
  Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
  Style: Default,Arial,50,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1

  [Events]
  Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
  Dialogue: 0,0:00:00.10,0:00:00.50,Default,,0,0,0,,{\\an8\\pos(500,100)}Station
  Dialogue: 0,0:00:00.20,0:00:00.60,Default,,0,0,0,,Mind the gap, please
  """

  @srt """
  1
  00:00:00,100 --> 00:00:00,500
  <i>Attention</i> à la marche
  """

  setup do
    _system = Principals.system!()
    %{inbox: inbox!()}
  end

  defp placed!(inbox, files) do
    prefix = unique_prefix()
    for {path, bytes} <- files, do: drop!(inbox, Path.join(prefix, path), bytes)
    ids = inbox |> acquire_settled!() |> acquired()
    Place.place_due(inbox)
    Normalize.normalize_due()

    ids
    |> Enum.map(&Ingest.get_acquisition!/1)
    |> Map.new(&{Path.basename(&1.inbox_path), manifestation_of(&1)})
  end

  defp manifestation_of(acquisition),
    do: Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

  # FLAC, because an AAC stream's priming moves every other stream of the file.
  defp film!(inbox, subtitles) do
    bytes = media!(:film, audio: [{"eng", "flac", nil}], subtitles: subtitles)
    %{"birthday.mkv" => film} = placed!(inbox, %{"home video/birthday.mkv" => bytes})
    tidied(film)
  end

  defp tidied(subject) do
    on_exit(fn ->
      for ordinal <- 0..3,
          do: Storage.delete(Presentation.location_for(subject, @profile, ordinal, "vtt"))
    end)

    subject
  end

  defp text(made), do: made.location |> Storage.path() |> File.read!()

  test "a track is written as WebVTT with its count of cues", %{inbox: inbox} do
    assert {:ok, made} = Generate.run(film!(inbox, [{"eng", "default", @ass}]), @profile)

    assert made.media_type == "text/vtt; charset=utf-8"
    assert made.descriptor == %{"cues" => 2, "codec" => "ass"}

    assert text(made) == """
           WEBVTT

           00:00:00.100 --> 00:00:00.500 line:20.0% position:50.0% align:center
           Station

           00:00:00.200 --> 00:00:00.600
           Mind the gap, please
           """
  end

  test "a track in another codec is read the same way", %{inbox: inbox} do
    assert {:ok, made} = Generate.run(film!(inbox, [{"fre", nil, @srt}]), @profile)

    assert made.descriptor == %{"cues" => 1, "codec" => "subrip"}
    assert text(made) =~ "00:00:00.100 --> 00:00:00.500\n<i>Attention</i> à la marche\n"
  end

  test "reading one track makes every text track of the file", %{inbox: inbox} do
    film = film!(inbox, [{"eng", nil, @ass}, {"jpn", nil, :pictures}, {"fre", nil, @srt}])

    assert {:ok, %{ordinal: 2} = made} = Generate.run(film, @profile, 2)
    assert text(made) =~ "Attention"

    assert %{held: held, failed: failed} = Presentation.ordinals(film, @profile)
    assert held |> Map.keys() |> Enum.sort() == [0, 2]
    assert text(held[0]) =~ "Station"
    assert Enum.empty?(failed)
  end

  test "a track of pictures and a track the file has not got are refused", %{inbox: inbox} do
    film = film!(inbox, [{"jpn", nil, :pictures}])

    assert Generate.run(film, @profile, 0) == {:refused, :track_of_pictures}
    assert Generate.run(film, @profile, 1) == {:refused, :no_such_track}
  end

  test "a track that cannot be followed is a finding of its own", %{inbox: inbox} do
    broken = String.replace(@ass, ",2,10,10,10,1", ",12,10,10,10,1")
    film = film!(inbox, [{"eng", nil, broken}, {"fre", nil, @srt}])

    assert {:error, "subtitles_not_understood", %{reason: "alignment 12"}} =
             Generate.run(film, @profile, 0)

    assert %{held: held, failed: failed} = Presentation.ordinals(film, @profile)
    assert Map.keys(held) == [1]
    assert failed == MapSet.new([0])
    assert Presentation.ask(film, @profile, 0) == :attempted_failed
  end

  describe "a subtitle file held beside a video" do
    defp beside!(inbox, bytes) do
      film = media!(:film)

      %{"Stalker.1979.en.srt" => subtitles} =
        placed!(inbox, %{
          "movies/Tarkovsky/Stalker.1979.mkv" => film,
          "movies/Tarkovsky/Stalker.1979.en.srt" => bytes
        })

      tidied(subtitles)
    end

    test "is its own subject", %{inbox: inbox} do
      assert {:ok, made} = Generate.run(beside!(inbox, @srt), @profile)
      assert text(made) =~ "<i>Attention</i> à la marche"
    end

    test "in an encoding nothing states is a finding that says so", %{inbox: inbox} do
      latin = :unicode.characters_to_binary(@srt, :utf8, :latin1)

      assert {:error, "subtitles_not_utf8", _detail} =
               Generate.run(beside!(inbox, latin), @profile)
    end
  end
end
