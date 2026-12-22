defmodule PluteusWeb.SubtitlesTest do
  @moduledoc "Subtitles offered, shown and described on the player."

  use PluteusWeb.ConnCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Pluteus.IngestFixtures
  import Pluteus.SeriesFixtures

  alias Pluteus.Preferences
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Generate
  alias Pluteus.Principals
  alias Pluteus.Storage
  alias Pluteus.Workers.GeneratePresentationAsset

  @srt "1\n00:00:00,100 --> 00:00:00,500\nMind the gap\n"

  setup %{conn: conn} do
    _system = Principals.system!()
    subject = a_subject()
    conn = conn |> through_proxy(subject) |> on_a_surface()
    _enrolled = get(conn, ~p"/everything")

    %{
      conn: conn,
      principal:
        Principals.principal_for(
          Application.fetch_env!(:pluteus, PluteusWeb.ForwardAuth)[:issuer],
          subject
        ),
      inbox: inbox!()
    }
  end

  test "spec-10 §12.2, §17.4 cues not read yet are asked for, and shown once they are", context do
    prefer(context, "subtitle_visibility", "on")
    film = film!(context, [{"eng", nil, @srt}])

    {:ok, live, _html} = live(context.conn, ~p"/works/#{film.work}/play")

    assert_enqueued(
      worker: GeneratePresentationAsset,
      args: %{"subject_id" => film.res, "profile" => "text-track"}
    )

    assert has_element?(live, "#player-subtitles-2", "being read from the file")
    assert has_element?(live, "#player-shown-said", "Reading from the file")
    refute has_element?(live, "track")

    read!(film.res)
    :ok = Presentation.broadcast(film.res)

    assert has_element?(live, "#player-subtitles-2", "1 line")
    refute has_element?(live, "#player-shown-said")

    assert has_element?(
             live,
             ~s|track#player-cues-2[srclang="en"]| <>
               ~s|[src="/manifestations/#{film.res}/presentation/text-track/0"]|
           )

    assert has_element?(
             live,
             ~s|#player-captions-shown[data-track="player-cues-2"][data-shown="true"]|
           )
  end

  test "spec-10 §12.2, §17.4 the cues are served at the address the track names", context do
    film = film!(context, [{"eng", nil, @srt}])
    read!(film.res)

    answer = get(context.conn, "/manifestations/#{film.res}/presentation/text-track/0")

    assert response(answer, 200) =~ "Mind the gap"
    assert get_resp_header(answer, "content-type") == ["text/vtt; charset=utf-8"]
  end

  test "spec-10 §12.2, §17.4 choosing a track uses it without showing it", context do
    film = film!(context, [{"eng", "default", @srt}, {"fre", nil, @srt}])
    read!(film.res)

    {:ok, live, _html} = live(context.conn, ~p"/works/#{film.work}/play")

    assert has_element?(live, ~s|#player-subtitles-2[aria-selected="true"]|, "the default track")

    live |> element("#player-subtitles-3") |> render_click()

    assert has_element?(live, ~s|#player-subtitles-3[aria-selected="true"]|, "French")
    assert has_element?(live, "track#player-cues-3")
    refute has_element?(live, "track#player-cues-2")
    assert has_element?(live, ~s|#player-captions-shown[data-shown="false"]|)
    assert Preferences.held_by(context.principal.id)["subtitle_visibility"] == "off"
  end

  test "spec-10 §12.2, §17.4 the language preferred is the one used, and is kept", context do
    film = film!(context, [{"eng", nil, @srt}, {"fre", nil, @srt}])
    prefer(context, "subtitle_visibility", "on")

    {:ok, live, _html} = live(context.conn, ~p"/works/#{film.work}/play")

    live
    |> form("#preference-subtitle_language-form", %{"value" => "fr"})
    |> render_change()

    assert has_element?(live, ~s|#player-subtitles-3[aria-selected="true"]|)
    assert Preferences.held_by(context.principal.id)["subtitle_language"] == "fr"

    live
    |> form("#preference-subtitle_language-form", %{"value" => "ja"})
    |> render_change()

    refute has_element?(live, ~s|#player-subtitles [aria-selected="true"]|)
    assert has_element?(live, "#player-shown-said", "None in Japanese")
  end

  test "spec-10 §12.2, §17.4 for foreign audio, it says why they are shown or are not", context do
    film =
      film!(context, [{"eng", nil, @srt}], [{"rus", "flac", "default"}, {"eng", "flac", nil}])

    read!(film.res)
    prefer(context, "subtitle_visibility", "foreign_audio")

    {:ok, live, _html} = live(context.conn, ~p"/works/#{film.work}/play")

    assert has_element?(live, "#player-shown-said", "On · audio in Russian")
    assert has_element?(live, ~s|#player-captions-shown[data-shown="true"]|)

    live |> element("#player-audio-2") |> render_click()

    assert has_element?(live, "#player-shown-said", "Off · audio in English")
    assert has_element?(live, ~s|#player-captions-shown[data-shown="false"]|)
  end

  test "spec-10 §12.2, §17.4 a video with no subtitles has none to turn on", context do
    film = film!(context, [])

    {:ok, live, _html} = live(context.conn, ~p"/works/#{film.work}/play")

    assert has_element?(live, ~s|#player-transport-#{film.res}[data-subtitles="none"]|)
    refute has_element?(live, "track")
  end

  test "spec-10 §12.2, §17.4 a browser that could not load them says so", context do
    film = film!(context, [{"eng", nil, @srt}])

    {:ok, live, _html} = live(context.conn, ~p"/works/#{film.work}/play")

    assert render_hook(live, "captions-not-loaded", %{}) =~
             "Subtitles failed to load"
  end

  test "spec-10 §12.2, §17.4 the next episode opens with the track chosen on this one", context do
    folder = unique_prefix()

    for name <- ["101 - Pilot.mkv", "102 - Square Peg.mkv"] do
      drop!(
        context.inbox,
        "#{folder}/Season 01/#{name}",
        media!(:film, subtitles: [{"eng", "default", @srt}, {"fre", nil, @srt}])
      )
    end

    drop!(context.inbox, "#{folder}/.plexmatch", """
    Title: Pinwheel
    Year: 1982
    Episode: S01E01: Season 01/101 - Pilot.mkv
    Episode: S01E02: Season 01/102 - Square Peg.mkv
    """)

    [first, second] = placed!(context.inbox)

    {:ok, live, _html} = live(context.conn, ~p"/works/#{first.work}/play")
    french = live |> element("#player-subtitles li", "French")

    render_click(french)
    render_hook(live, "medium-finished", %{"position_ms" => 1_000, "still" => true})
    live |> element("#player-offer-take") |> render_click()
    assert_patched(live, ~p"/works/#{second.work}/play")

    assert has_element?(live, ~s|#player-subtitles [aria-selected="true"]|, "French")
  end

  defp prefer(%{principal: principal}, key, value),
    do: {:ok, _set} = Preferences.set(principal.id, key, value)

  defp film!(%{inbox: inbox}, subtitles, audio \\ [{"eng", "flac", nil}]) do
    drop!(
      inbox,
      "#{unique_prefix()}/home video/duck.mkv",
      media!(:film, audio: audio, subtitles: subtitles)
    )

    [film] = placed!(inbox)
    film
  end

  defp read!(subject) do
    {:ok, _made} = Generate.run(subject, "text-track", 0)

    on_exit(fn ->
      for ordinal <- 0..1,
          do: Storage.delete(Presentation.location_for(subject, "text-track", ordinal, "vtt"))
    end)
  end
end
