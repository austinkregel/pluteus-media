defmodule Pluteus.Playback.SubtitlesTest do
  @moduledoc """
  The subtitle tracks of a holding, which is in use, and whether it is shown
  ([spec-10] §12.2, §17.4).
  """

  use Pluteus.DataCase, async: true

  import Pluteus.IngestFixtures
  import Pluteus.SeriesFixtures

  alias Pluteus.Catalog.Profile
  alias Pluteus.Playback
  alias Pluteus.Playback.Subtitles
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Generate
  alias Pluteus.Principals
  alias Pluteus.Storage

  @srt "1\n00:00:00,100 --> 00:00:00,500\nMind the gap\n"

  describe "the track in use" do
    test "is the one chosen, over the language preferred" do
      tracks = [track("1", "eng"), track("2", "fre")]

      assert in_use(tracks, "2", %{"subtitle_language" => "en"}) == "2"
    end

    test "is the first in the language preferred, however the file writes it" do
      tracks = [track("1", "fre"), track("2", "eng"), track("3", "en-GB")]

      assert in_use(tracks, nil, %{"subtitle_language" => "en"}) == "2"
      assert in_use(tracks, nil, %{"subtitle_language" => "en-GB"}) == "3"
    end

    test "is none where none is in the language preferred" do
      assert in_use([track("1", "fre")], nil, %{"subtitle_language" => "en"}) == nil
    end

    test "is the file's default, and one of every line before a forced one or a commentary" do
      assert in_use([track("1", "eng"), track("2", "fre", ["default"])], nil) == "2"

      assert in_use([track("1", "eng", ["default", "forced"]), track("2", "eng")], nil) == "2"
      assert in_use([track("1", "eng", ["comment"]), track("2", "eng")], nil) == "2"
      assert in_use([track("1", "eng", ["forced"])], nil) == "1"
    end

    test "is never pictures, or one whose cues could not be read, even where chosen" do
      tracks = [track("1", "eng", [], :pictures), track("2", "eng", [], :failed)]

      assert in_use(tracks, "1") == nil
      assert in_use(tracks ++ [track("3", "eng", [], :unread)], "1") == "3"
    end
  end

  describe "whether it is shown" do
    test "follows the switch where it is off or on" do
      track = track("1", "eng")

      assert shown(track, "eng", "off") == {:hidden, :off}
      assert shown(track, "eng", "on") == {:shown, :on}
      assert shown(nil, "eng", "on") == {:hidden, :nothing}
    end

    test "for foreign audio, follows whether the audio is in the language the person reads" do
      track = track("1", "eng")

      assert shown(track, "rus", "foreign_audio") == {:shown, :foreign}
      assert shown(track, "eng", "foreign_audio") == {:hidden, :familiar}
      assert shown(track, nil, "foreign_audio") == {:hidden, :unknown}

      russian = %{"subtitle_language" => "ru"}

      assert shown(track, "rus", "foreign_audio", russian) == {:hidden, :familiar}
      assert shown(track, "eng", "foreign_audio", russian) == {:shown, :foreign}
      assert shown(track, "eng", "foreign_audio", %{"language" => "ru"}) == {:shown, :foreign}
    end
  end

  test "the same track of another holding is one in its language, under its title and flags" do
    dialogue = %{track("1", "eng") | title: "Dialogue"}
    signs = %{track("2", "eng", ["default"]) | title: "Signs"}
    another = %{track("7", "eng", ["default"]) | title: "Dialogue"}

    assert Subtitles.alike([signs, dialogue], another) == dialogue
    assert Subtitles.alike([signs], another) == nil
    assert Subtitles.alike([signs], nil) == nil
  end

  describe "the tracks of a holding" do
    setup do
      _system = Principals.system!()
      %{inbox: inbox!()}
    end

    test "are the file's own in its order, and say whether their cues are held", %{inbox: inbox} do
      film =
        film!(inbox, "duck.mkv",
          subtitles: [{"eng", "default", @srt}, {"jpn", nil, :pictures}, {"fre", "forced", @srt}]
        )

      assert [
               %{key: "2", language: "eng", default?: true, state: :unread},
               %{key: "3", language: "jpn", default?: false, state: :pictures},
               %{key: "4", language: "fre", disposition: ["forced"], state: :unread}
             ] = tracks(film)

      {:ok, _made} = Generate.run(film.res, "text-track", 0)
      tidied(film.res)

      assert [%{state: {:held, 1}}, %{state: :pictures}, %{state: {:held, 1}}] = tracks(film)
    end

    test "are the files beside it too, read from their names", %{inbox: inbox} do
      film =
        film!(inbox, "duck.mkv", [], %{
          "duck.1.hi.srt" => @srt,
          "duck.en.forced.srt" => @srt,
          "duck.en.hi.srt" => @srt,
          "duck.pt-BR.srt" => @srt,
          "duck.sdh.srt" => @srt,
          "duck.srt" => @srt
        })

      assert [
               %{file: "duck.1.hi.srt", language: "hi", disposition: []},
               %{file: "duck.en.forced.srt", language: "en", disposition: ["forced"]},
               %{file: "duck.en.hi.srt", language: "en", disposition: ["hearing_impaired"]},
               %{file: "duck.pt-BR.srt", language: "pt-BR", disposition: []},
               %{file: "duck.sdh.srt", language: nil, disposition: ["hearing_impaired"]},
               %{file: "duck.srt", language: nil, disposition: []}
             ] = beside = tracks(film)

      assert Enum.all?(beside, &(&1.state == :unread and &1.key == &1.subject))
    end
  end

  defp film!(inbox, name, opts, beside \\ %{}) do
    folder = "#{unique_prefix()}/home video"
    audio = [audio: [{"eng", "flac", nil}]]

    drop!(inbox, "#{folder}/#{name}", media!(:film, opts ++ audio))
    for {name, bytes} <- beside, do: drop!(inbox, "#{folder}/#{name}", bytes)

    [film] = placed!(inbox)
    film
  end

  defp tracks(%{work: work}) do
    {:ok, playable} = Playback.for_work(work, Principals.system!().id, %Profile{})

    Subtitles.tracks(playable, Playback.medium(playable).subtitle)
  end

  defp tidied(subject) do
    on_exit(fn ->
      for ordinal <- 0..2,
          do: Storage.delete(Presentation.location_for(subject, "text-track", ordinal, "vtt"))
    end)
  end

  defp in_use(tracks, chosen, preferences \\ %{}) do
    track =
      Subtitles.in_use(tracks, chosen, Map.merge(%{"subtitle_language" => "any"}, preferences))

    track && track.key
  end

  defp shown(track, audio, visibility, preferences \\ %{}) do
    Subtitles.shown(
      track,
      audio,
      Map.merge(
        %{"subtitle_visibility" => visibility, "subtitle_language" => "any", "language" => "any"},
        preferences
      )
    )
  end

  defp track(key, language, disposition \\ [], state \\ {:held, 1}) do
    %{
      key: key,
      subject: "a holding",
      ordinal: 0,
      language: language,
      title: nil,
      file: nil,
      default?: "default" in disposition,
      disposition: disposition,
      state: state
    }
  end
end
