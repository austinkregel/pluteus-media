defmodule PluteusWeb.SurfaceLiveTest do
  @moduledoc """
  The surface a holding's category is presented on (spec-10 §12.1, §10.1, §11.2).

  What is asserted here is the boundary rather than the drawing: that a path beneath a
  res reaches the surface its category names and nothing else, that the four refusals
  are refusals, and that a player reserves a box before any byte of the medium arrives.
  """

  use PluteusWeb.ConnCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Ecto.Query, only: [from: 2]
  import Pluteus.IngestFixtures

  alias Pluteus.Annotations
  alias Pluteus.Annotations.Annotation
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.MatchRecord
  alias Pluteus.Matching.Registry, as: Matching
  alias Pluteus.Paging
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Generate
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Presentation.Registry
  alias Pluteus.Principals
  alias Pluteus.Reading
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias Pluteus.Workers.GeneratePresentationAsset
  alias PluteusWeb.Surfaces.Listening, as: Listen

  @t0 ~U[2026-09-18 12:00:00.000000Z]

  setup %{conn: conn} do
    _system = Principals.system!()

    %{conn: conn |> through_proxy(a_subject()) |> on_a_surface(), inbox: inbox!()}
  end

  describe "§12.1, §10.1. A category is presented beneath the address its res has" do
    test "a holding played reaches the player", %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ "Duck and Cover"
      assert html =~ ~s|id="player-picture"| or html =~ ~s|id="player-refusal"|
    end

    test "a holding read reaches the reader", %{conn: conn} do
      letter = named("A letter", "document")

      {:ok, _live, html} = live(conn, ~p"/works/#{letter}/read")

      assert html =~ "A letter"
    end

    # Every segment the router carries comes from the registry, so a category named
    # there and addressed nowhere would be a route to nothing.
    test "every segment the router builds is one a category is presented at" do
      addressed = Surfaces.surfaces()

      for category <- Surfaces.presented_categories(),
          surface = Surfaces.surface_of(category),
          surface != nil do
        assert surface in addressed,
               "#{category} is presented at #{surface}, which the router does not build"
      end

      assert addressed == ["play", "read", "view"]
    end
  end

  describe "§10.1. A path beneath a res refuses what it does not name" do
    test "an identifier that is not one is not found", %{conn: conn} do
      assert_raise PluteusWeb.NotFoundError, ~r/is not an identifier/, fn ->
        live(conn, ~p"/works/not-a-uuid/play")
      end
    end

    test "a work nobody holds is not found", %{conn: conn} do
      assert_raise PluteusWeb.NotFoundError, ~r/no holding is held/, fn ->
        live(conn, ~p"/works/#{Ecto.UUID.generate()}/play")
      end
    end

    test "a surface the category is not presented on is not found", %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      assert_raise PluteusWeb.NotFoundError, ~r/not presented/, fn ->
        live(conn, ~p"/works/#{film}/read")
      end
    end

    # The identifier stays refused rather than becoming someone else's, so this is not
    # the same answer as a work nobody holds.
    test "a recycled holding is gone, not absent", %{conn: conn} do
      film = named("Duck and Cover", "home_video")
      {:ok, principal} = Principals.create_principal(%{role: "member"})
      {:ok, _recycling} = Lifecycle.recycle(film, principal.id)

      assert_raise PluteusWeb.GoneError, ~r/recycle bin/, fn ->
        live(conn, ~p"/works/#{film}/play")
      end
    end
  end

  describe "§11.2. A player reserves its box before the medium arrives" do
    # A page that reflows as its medium loads moves what a person was reaching for. The
    # holding here has no bytes at all, so what is reserved is §20's own figure for the
    # category and not a measurement.
    test "a holding nothing has probed still reserves the category's ratio",
         %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ "aspect-ratio: 1.7778"
    end

    test "a holding with no file says so inside the box it reserved", %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-refusal"|
      assert html =~ "No file is held for this."
    end
  end

  describe "§8.1, §11.3. The player says what it is playing before it plays it" do
    # The key frame stands in the picture until the medium plays, so the surface shows what
    # the holding looks like rather than a box of whatever the first frame decodes to.
    test "the key frame is the picture's poster where it is held, and asked for where not",
         %{conn: conn, inbox: inbox} do
      film = a_moving_picture(inbox)
      manifestation = manifestation_of(film)

      {:ok, _live, asked} = live(conn, ~p"/works/#{film}/play")

      refute asked =~ ~s|poster=|

      {:ok, made} = Generate.run(manifestation, Registry.key_frame()["name"])
      on_exit(fn -> Storage.delete(made.location) end)

      {:ok, _live, held} = live(conn, ~p"/works/#{film}/play")

      assert held =~
               ~s|poster="/manifestations/#{manifestation}/presentation/#{made.profile}"|
    end

    test "the line beneath the name says how long it runs", %{conn: conn, inbox: inbox} do
      film = a_moving_picture(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, "#surface-said", "0:11")
    end

    test "a holding nothing dates or credits says only its length",
         %{conn: conn, inbox: inbox} do
      film = a_moving_picture(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert live |> element("#surface-said") |> render() =~ ~r|>\s*0:11\s*</p>|
    end

    # §8.1: the alternatives are one action away from the primary action, and that action
    # states how many there are. The player carries the primary action, so it carries the
    # door too.
    test "a film held in two versions offers the other, counted, from the player",
         %{conn: conn} do
      film = named("Duck and Cover", "home_video")
      {:ok, _version} = Catalog.add_expression(film, "Duck and Cover, restored")

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(
               live,
               ~s|#surface-alternatives[href="/works/#{film}#entity-band-5"]|,
               "1 other version"
             )
    end

    # The player is where a film lands, so its own page — the facts, credits, copies and
    # notes — is reached from it in one step, named for what the holding is.
    test "the player leads to the holding's own page, named for its kind", %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(
               live,
               ~s|#surface-about[href="/works/#{film}"]|,
               "About this home video"
             )
    end

    test "a film's page is named for one film", %{conn: conn} do
      film = named("Duck and Cover", "film")

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, ~s|#surface-about[href="/works/#{film}"]|, "About this film")
      refute has_element?(live, "#surface-about", "About this films")
    end

    test "a film held in one version offers no door to others", %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      refute has_element?(live, "#surface-alternatives")
    end
  end

  describe "§12.2. The medium's own tracks, each choice its own state" do
    test "the audio tracks a file carries are listed, by what the file states",
         %{conn: conn, inbox: inbox} do
      # Two audio tracks, one Russian and one English, which is what the fixture's
      # container declares. What a person may choose between is a property of the
      # bytes rather than of the work, so it is read from them.
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, "#player-audio", "rus")
      assert has_element?(live, "#player-audio", "eng")

      # The codec in the household's words for it, and what the container flags say a
      # track is beside its language (§17.4): the English one is marked as commentary.
      assert has_element?(live, "#player-audio", "FLAC")
      assert has_element?(live, "#player-audio", "AAC")
      assert has_element?(live, ~s|#player-audio-2|, "eng · Commentary")
      refute has_element?(live, "#player-audio", "flac")
    end

    # A.9.3: a track is a value, not an action, so the picker is a listbox. The heading
    # names it; there is one tab stop, on the chosen option or else the first; and an
    # option holds nothing a person can press, since a listbox may not.
    test "each picker is a listbox of options, named by its heading, with one tab stop",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(
               live,
               ~s|#player-audio ul[role="listbox"][aria-labelledby="player-audio-heading"][phx-hook="Listbox"]|
             )

      refute has_element?(live, "#player-audio button")
      refute has_element?(live, "#player-audio [aria-pressed]")
      refute has_element?(live, "#player-audio[aria-labelledby]")

      assert has_element?(live, ~s|#player-audio-1[role="option"][aria-selected="false"]|)
      assert has_element?(live, ~s|#player-audio-2[role="option"][aria-selected="false"]|)

      # Nothing is marked default in the fixture, so the stop is on the first option.
      assert has_element?(live, ~s|#player-audio-1[tabindex="0"]|)
      assert has_element?(live, ~s|#player-audio-2[tabindex="-1"]|)

      live |> element("#player-audio-2") |> render_click()

      assert has_element?(live, ~s|#player-audio-1[tabindex="-1"]|)
      assert has_element?(live, ~s|#player-audio-2[tabindex="0"][aria-selected="true"]|)
    end

    test "a medium carrying no subtitles says so rather than offering none",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ "None held."
    end

    test "the picture is a video element pointed at the bytes",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-medium"|
      assert html =~ "<video"
      assert html =~ "/content"
    end

    # The medium carries no controls of its own: §12.3's are below it, and two sets
    # over one medium leaves a person pressing whichever they reached first.
    test "the medium carries no second set of controls", %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      refute html =~ ~s|<video id="player-medium" controls|
      assert html =~ ~s|phx-hook="Player"|
    end

    # A.8.3: the hook flips aria-pressed and nothing else, so the glyph follows that
    # attribute in the stylesheet, and forced colours, which takes the fill, keeps it.
    test "mute draws both glyphs, and aria-pressed decides which shows",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, ~s|#player-mute[class~="group"][aria-pressed="false"]|)

      sounding =
        live |> element(~s|#player-mute svg[class~="group-aria-pressed:hidden"]|) |> render()

      muted =
        live
        |> element(~s|#player-mute svg[class~="hidden"][class~="group-aria-pressed:block"]|)
        |> render()

      assert sounding =~ drawing("hero-speaker-wave-mini")
      assert muted =~ drawing("hero-speaker-x-mark-mini")
    end

    # §11.3's frames, which a person scrubbing is shown. The surface carries the figures
    # that find a frame in the sprite rather than the frame: which one to show follows
    # from a position the server does not have.
    test "the frames are offered where they are held, and asked for where they are not",
         %{conn: conn, inbox: inbox} do
      # Longer than one interval, because §20 puts a frame every ten seconds and a
      # holding shorter than that has no frame to put anywhere.
      film = a_moving_picture(inbox)
      manifestation = manifestation_of(film)

      {:ok, _live, asked} = live(conn, ~p"/works/#{film}/play")

      # Nothing has made them yet, so the first visit shows none and asks.
      refute asked =~ ~s|id="player-trickplay"|

      {:ok, made} = Generate.run(manifestation, Registry.trickplay()["name"])
      on_exit(fn -> Storage.delete(made.location) end)

      {:ok, _live, held} = live(conn, ~p"/works/#{film}/play")

      assert held =~ ~s|id="player-trickplay"|
      assert held =~ ~s|data-interval="10000"|
      assert held =~ ~s|data-frame-width="320"|
    end

    # The canvas's own note on this board: a pill reading "Direct play — no transcode"
    # asserts an outcome nothing has established. What this deployment can state is what
    # it handed over, which is the stored bytes under the media type it served them as.
    test "the surface states what it served, not what will happen",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-delivery"|
      assert html =~ "Served as held"
      assert html =~ "Matroska"
    end

    # Whether the bytes play is the browser's answer, so it is the browser that reports
    # it and the surface that words it: §8.5 keeps a media error code off a surface.
    test "a browser that will not play it says so on the surface",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, html} = live(conn, ~p"/works/#{film}/play")

      refute html =~ ~s|id="player-stopped"|

      render_hook(live, "medium-refused", %{"code" => 4, "said" => "unsupported codec"})

      assert render(live) =~ "This browser does not play what this is held as."
      assert render(live) =~ "unsupported codec"

      # A.9.3 reserves an alert for playback failing, which this is.
      assert has_element?(live, ~s|#player-stopped[role="alert"]|)
    end

    # §12.2 and spec-01 §8.6 keep three things apart: which audio plays, which subtitle
    # track is chosen, and whether subtitles are shown at all. The third outlives the
    # holding, so it is the principal's and not this page's.
    test "whether subtitles are shown is a third state, and it is kept",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-shown"|
      assert has_element?(live, ~s|[phx-value-key="subtitle_visibility"][aria-pressed="true"]|)

      live
      |> element(~s|button[phx-value-key="subtitle_visibility"]|, "Foreign audio")
      |> render_click()

      assert has_element?(
               live,
               ~s|button[value="foreign_audio"][aria-pressed="true"]|
             )

      # Choosing it says nothing about which track is chosen, which §12.2 forbids
      # collapsing into one setting.
      refute has_element?(live, ~s|#player-subtitles [aria-selected="true"]|)
    end

    # §17.4 requires a caption's presentation be adjustable and persisted per principal,
    # and names no property of it; these four are what this deployment draws and §20 is
    # where their values live.
    test "a caption is drawn as this principal asked", %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-captions"|

      for key <- PluteusWeb.Settings.keys(:captions) do
        assert has_element?(live, ~s|[phx-value-key="#{key}"]|) or
                 has_element?(live, ~s|#preference-#{key}|),
               "#{key} is a caption setting and nothing offers it"
      end
    end

    test "choosing a track holds the choice, and holds the other apart from it",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      # The fixture's container marks no track default, so nothing is in use to mark.
      refute has_element?(live, ~s|#player-audio [aria-selected="true"]|)

      live |> element("#player-audio-2") |> render_click()

      assert has_element?(live, ~s|#player-audio-2[aria-selected="true"]|)

      # §12.2 keeps the two apart: choosing audio says nothing about subtitles.
      refute has_element?(live, ~s|#player-subtitles [aria-selected="true"]|)
    end

    # A.8.3: a state that exists is marked. Until a person chooses, the track in use is the
    # one the container marks default.
    test "the track the container marks default is drawn as chosen until another is",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox, audio: [{"rus", "flac", "default"}, {"eng", "aac", "comment"}])

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(
               live,
               ~s|#player-audio-1[aria-selected="true"][tabindex="0"]|,
               "the default track"
             )

      live |> element("#player-audio-2") |> render_click()

      refute has_element?(live, ~s|#player-audio-1[aria-selected="true"]|)
    end

    # §17.4: a subtitle track says its classification beside its language, which its
    # container flags establish or nothing does, and a track of pictures says so.
    test "a subtitle track says what kind it is, and that pictures of text cannot be searched",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)
      held = manifestation_of(film)

      acquisition =
        Repo.one!(
          from a in Pluteus.Ingest.Acquisition,
            join: d in DigitalItem,
            on: d.id == a.digital_item_id,
            where: d.manifestation_id == ^held
        )

      subtitles = [
        %{
          "kind" => "subtitle",
          "codec" => "hdmv_pgs_subtitle",
          "language" => "eng",
          "disposition" => ["hearing_impaired"]
        },
        %{"kind" => "subtitle", "codec" => "subrip", "language" => "fra", "disposition" => []}
      ]

      acquisition
      |> Ecto.Changeset.change(streams: acquisition.streams ++ subtitles)
      |> Repo.update!()

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      sdh = length(acquisition.streams)

      assert has_element?(live, ~s|#player-subtitles-#{sdh}|, "eng · SDH")
      assert has_element?(live, ~s|#player-subtitles-#{sdh}|, "Image-based — cannot be searched")
      assert has_element?(live, ~s|#player-subtitles-#{sdh + 1}|, "fra · Kind unknown")
      refute has_element?(live, ~s|#player-subtitles-#{sdh + 1}|, "Image-based")
    end

    test "a choice of a selection the player does not draw is refused, not recorded",
         %{conn: conn, inbox: inbox} do
      # The kind arrives from the client. Made into an atom it would add whatever key was
      # sent beside the two selections, so it is matched against the two instead.
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      Process.flag(:trap_exit, true)

      {{:function_clause, [{PluteusWeb.SurfaceLive, :track_kind, ["volume"], _at} | _rest]},
       _call} =
        catch_exit(render_click(live, "choose-track", %{"kind" => "volume", "index" => "0"}))
    end
  end

  describe "§12.1, §11.2. A photograph is looked at, and its box is reserved" do
    # The widest width is asked for by the page, which says it is being made until it is.
    # The browser is offered only the widths held, so none it picks answers with nothing.
    test "the viewer asks for the picture at the manifestation's own address",
         %{conn: conn, inbox: inbox} do
      photo = a_photograph(inbox)
      borne = manifestation_of(photo)

      {:ok, live, html} = live(conn, ~p"/works/#{photo}/view")

      refute html =~ ~s|id="player-medium"|
      assert has_element?(live, ~s|#viewer-picture-absent[data-state="not_yet_examined"]|)
      refute has_element?(live, "#viewer-image")

      :ok = perform_job(GeneratePresentationAsset, %{subject_id: borne, profile: "image-2048"})
      made = Presentation.get(borne, "image-2048")
      on_exit(fn -> Storage.delete(made.location) end)

      path = "/manifestations/#{borne}/presentation/image-2048"
      assert has_element?(live, ~s|img#viewer-image[src="#{path}"][srcset="#{path} 2048w"]|)
      refute has_element?(live, "#viewer-picture-absent")
    end

    # §20's assumed ratio for the category, since nothing has probed these bytes. A box
    # that collapsed to nothing and grew would move what a person was reaching for.
    test "a holding nothing has probed still reserves the category's ratio",
         %{conn: conn} do
      photo = named("A photograph", "photograph")

      {:ok, _live, html} = live(conn, ~p"/works/#{photo}/view")

      assert html =~ "aspect-ratio: 1.5"
    end

    # A still image is a container with no duration — ffprobe's format block has no such
    # field for a JPEG — and a photograph is not zero milliseconds long. The surface
    # asks what is playable before it knows the category, so a reading with no length
    # has to be an answer rather than a raise.
    test "a photograph whose bytes were read has no length, and still renders",
         %{conn: conn, inbox: inbox} do
      photo = a_photograph(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{photo}/view")

      assert html =~ ~s|id="viewer-picture-absent"|
    end

    test "a photograph is not offered a transport", %{conn: conn} do
      photo = named("A photograph", "photograph")

      {:ok, _live, html} = live(conn, ~p"/works/#{photo}/view")

      refute html =~ ~s|id="player-transport"|
      assert html =~ ~s|id="transport-live"|
    end
  end

  describe "§5.3, §15.3, §15.4. Where a photograph was taken, and the finer place proposed" do
    setup do
      photo = named("A photograph", "photograph")
      system = Principals.system!().id

      {michigan, united_states, grand_rapids, candidate} =
        Pluteus.Actor.as(system, fn ->
          united_states = a_place("United States")
          michigan = a_place("Michigan")
          grand_rapids = a_place("Grand Rapids")

          {:ok, _} = Catalog.associate(michigan, united_states, "place-within-place", :automatic)
          {:ok, _} = Catalog.associate(grand_rapids, michigan, "place-within-place", :automatic)
          {:ok, _} = Catalog.associate(photo, michigan, "place-of-capture", :automatic)

          {michigan, united_states, grand_rapids, proposed!(photo, grand_rapids, michigan)}
        end)

      %{
        photo: photo,
        michigan: michigan,
        united_states: united_states,
        grand_rapids: grand_rapids,
        candidate: candidate
      }
    end

    test "the place recorded is said with what contains it, and who put it there", %{
      conn: conn,
      photo: photo,
      michigan: michigan,
      candidate: candidate
    } do
      {:ok, _live, html} = live(conn, ~p"/works/#{photo}/view")

      assert html =~ ~s|id="viewer-place-#{michigan}"|
      assert html =~ "Taken in"
      # §7: each name isolated in its own direction.
      assert html =~ said(["Michigan", "United States"])
      assert html =~ "Matched from the photograph&#39;s own location"
      # §15.1: correctable where it is shown.
      assert html =~ ~s|id="viewer-wrong-place-#{michigan}"|

      assert html =~ "Possibly taken in " <> said(["Grand Rapids"])
      assert html =~ ~s|id="viewer-taken-here-#{candidate}"|
      assert html =~ ~s|id="viewer-not-here-#{candidate}"|
    end

    test "taking the proposal records the finer place as the household's own, and undoes", %{
      conn: conn,
      photo: photo,
      michigan: michigan,
      grand_rapids: grand_rapids,
      candidate: candidate
    } do
      {:ok, live, _html} = live(conn, ~p"/works/#{photo}/view")

      html = live |> element("#viewer-taken-here-#{candidate}") |> render_click()

      assert html =~ ~s|id="viewer-place-#{grand_rapids}"|
      assert html =~ said(["Grand Rapids", "Michigan", "United States"])
      assert html =~ "Confirmed by the household"
      refute html =~ "Matched from the photograph&#39;s own location"
      refute html =~ "Possibly taken in"
      assert Repo.get!(Candidate, candidate).decision == :place_of_capture

      # §15.4: the decision is undone where it is shown, and what it replaced comes back.
      html = live |> element("#viewer-undo-#{candidate}") |> render_click()

      assert html =~ ~s|id="viewer-place-#{michigan}"|
      assert html =~ "Matched from the photograph&#39;s own location"
      assert html =~ "Possibly taken in " <> said(["Grand Rapids"])
      assert Repo.get!(Candidate, candidate).decision == nil
    end

    test "declining it keeps what was matched, says so, and undoes", %{
      conn: conn,
      photo: photo,
      candidate: candidate
    } do
      {:ok, live, _html} = live(conn, ~p"/works/#{photo}/view")

      html = live |> element("#viewer-not-here-#{candidate}") |> render_click()

      assert html =~ said(["Michigan", "United States"])
      refute html =~ "Possibly taken in"
      assert html =~ "Not taken in " <> said(["Grand Rapids"])
      assert Repo.get!(Candidate, candidate).decision == :distinct

      html = live |> element("#viewer-undo-#{candidate}") |> render_click()

      assert html =~ "Possibly taken in " <> said(["Grand Rapids"])
      refute html =~ "Not taken in"
    end

    test "§15.1: a matched place said to be wrong is withdrawn, stays declined, and undoes", %{
      conn: conn,
      photo: photo,
      michigan: michigan
    } do
      {:ok, live, _html} = live(conn, ~p"/works/#{photo}/view")

      html = live |> element("#viewer-wrong-place-#{michigan}") |> render_click()

      refute html =~ ~s|id="viewer-place-#{michigan}"|
      assert html =~ ~s|id="viewer-place-absent"|
      assert html =~ "not yet examined"
      assert html =~ "Not taken in " <> said(["Michigan"])

      [left, right] = Enum.sort([photo, michigan])
      rejection = Repo.get_by!(Candidate, left_id: left, right_id: right)
      assert {rejection.signal, rejection.decision} == {:member, :distinct}

      html = live |> element("#viewer-undo-#{rejection.id}") |> render_click()

      assert html =~ ~s|id="viewer-place-#{michigan}"|
      refute html =~ "Not taken in " <> said(["Michigan"])
    end

    test "a place no name of which this profile may see is still named, not dropped", %{
      conn: conn
    } do
      # Matching names a place with GeoNames as the assigner, which resolution shows to no
      # profile; §5.3 names such a res by §6.3's composed name rather than failing.
      photo = named("A photograph taken somewhere", "photograph")

      place =
        Pluteus.Actor.as(Principals.system!().id, fn ->
          {:ok, %{res: source}} =
            Catalog.create_named_res(:collective_agent, %{
              nomen_string: "GeoNames",
              provenance: :automatic
            })

          {:ok, place} = Catalog.create_res(%{kind: :place})

          {:ok, _} =
            Catalog.create_nomen(%{
              res_id: place.id,
              nomen_string: "Michigan",
              provenance: :automatic,
              assigner_id: source.id,
              language_unknown: true
            })

          {:ok, _} = Catalog.associate(photo, place.id, "place-of-capture", :automatic)
          place.id
        end)

      {:ok, _live, html} = live(conn, ~p"/works/#{photo}/view")

      assert html =~ ~s|id="viewer-place-#{place}"|
      assert html =~ "Taken in"
    end

    test "spec-01 §7.3: a name a source gave is everyone's to see", %{conn: conn} do
      photo = named("A photograph taken in Michigan", "photograph")

      Pluteus.Actor.as(Principals.system!().id, fn ->
        {:ok, %{res: source}} =
          Catalog.create_named_res(:collective_agent, %{
            nomen_string: "GeoNames",
            provenance: :automatic
          })

        Repo.insert!(%Pluteus.Matching.SourceAgent{source: "geonames", agent_id: source.id})
        {:ok, place} = Catalog.create_res(%{kind: :place})

        {:ok, _} =
          Catalog.create_nomen(%{
            res_id: place.id,
            nomen_string: "Michigan",
            provenance: :automatic,
            assigner_id: source.id,
            language_unknown: true
          })

        {:ok, _} = Catalog.associate(photo, place.id, "place-of-capture", :automatic)
      end)

      {:ok, _live, html} = live(conn, ~p"/works/#{photo}/view")

      assert html =~ "<bdi>Michigan</bdi>"
    end

    test "§5.2: a photograph with no place recorded says the state of the field", %{conn: conn} do
      photo = named("Another photograph", "photograph")

      {:ok, _live, html} = live(conn, ~p"/works/#{photo}/view")

      assert html =~ ~s|id="viewer-place-absent"|
      assert html =~ "Taken in"
      assert html =~ "not yet examined"
    end
  end

  # A place's names as the viewer says them: each isolated in its own direction ([spec-10]
  # §7), separated by a comma.
  defp said(names) do
    {init, [last]} = Enum.split(names, -1)
    Enum.map_join(init, &"<span><bdi>#{&1}</bdi>, </span>") <> "<span><bdi>#{last}</bdi></span>"
  end

  defp a_place(name) do
    {:ok, place} = Catalog.create_res(%{kind: :place})

    {:ok, _} =
      Catalog.create_nomen(%{res_id: place.id, nomen_string: name, provenance: :automatic})

    place.id
  end

  # A finer place matching raised for a photograph, with the match record holding why: the
  # coarser place it recorded, as Apply concludes one.
  defp proposed!(photo, place, recorded) do
    record =
      %MatchRecord{}
      |> MatchRecord.keyed_changeset(%{
        res_id: photo,
        scheme: "geonames",
        source_kind: :corpus,
        source: "geonames",
        rank: "corpus",
        rank_order: Matching.rank_order(),
        query: %{"latitude" => 42.96, "longitude" => -85.67, "accuracy" => nil},
        state: :keyed
      })
      |> Repo.insert!()
      |> MatchRecord.resolved_changeset(%{
        response: %{"neighbours" => []},
        basis: :resemblance,
        snapshot_on: ~D[2026-11-06],
        state: :resolved
      })
      |> Repo.update!()
      |> MatchRecord.concluded_changeset(%{
        state: :applied,
        conclusion: %{
          "recorded" => %{"place_id" => recorded},
          "candidate" => %{"place_id" => place}
        }
      })
      |> Repo.update!()

    [left, right] = Enum.sort([photo, place])

    %Candidate{}
    |> Candidate.raised_changeset(%{
      left_id: left,
      right_id: right,
      detected_at: DateTime.utc_now(),
      proposed: :place_of_capture,
      source: "geonames",
      match_record_id: record.id
    })
    |> Repo.insert!()
    |> Map.fetch!(:id)
  end

  describe "§12.1, §11.5. A publication is read a division at a time" do
    test "the text is shown divided as the publication divides it",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, html} = live(conn, ~p"/works/#{book}/read")

      assert html =~ "Dear Ada and Thomas"
      refute html =~ "Write when you can"
      assert html =~ "Page 1 of 2"

      live |> element(~s|#reader-position button[phx-value-to="1"]|) |> render_click()

      assert render(live) =~ "Write when you can"
      assert has_element?(live, "#reader-position", "Page 2 of 2")
    end

    # A position past the end is the end. A person pressing the last page twice, or a
    # slider arriving at a figure from a copy with more pages in it, has not asked for
    # a page the publication does not have.
    test "a position outside the publication is clamped to it", %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")

      live |> element("#reader-at") |> render_change(%{"to" => "40"})

      assert has_element?(live, "#reader-position", "Page 2 of 2")
    end

    # The column is what has been marked. With nothing marked it has nothing to show, and
    # the text is given its width.
    test "the marked passages are shown where a passage is marked, and not otherwise",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{book}/read")
      refute html =~ ~s|id="reader-marks"|

      [copy] = Reading.copies(book)
      {:ok, member} = Principals.create_principal(%{role: "member"})

      {:ok, %{address: address}} =
        Catalog.create_address(copy.id, %{
          selector_type: :text_quote,
          quote_exact: "Dear Ada and Thomas",
          quote_prefix: "",
          quote_suffix: ""
        })

      {:ok, _mark} =
        Annotations.annotate(%{
          target_id: address.id,
          body_type: "comment",
          body: %{"text" => "The opening."},
          principal_id: member.id
        })

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")
      assert has_element?(live, "#reader-marks", "Dear Ada and Thomas")
    end

    test "the copy being read is named, and so is every other copy",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{book}/read")

      assert html =~ "Held as"
      assert html =~ "PDF"
    end

    # The copy is named by a parameter of the surface rather than by an address of its
    # own, so one the household does not hold is the same answer as a work it does not
    # hold: not found.
    test "a copy nobody holds is not found", %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      assert_raise PluteusWeb.NotFoundError, ~r/no copy of this is held/, fn ->
        live(conn, ~p"/works/#{book}/read?held=#{Ecto.UUID.generate()}")
      end
    end

    # §11.6 answers an artefact nobody has made and one there is nothing to make alike,
    # and §5.2 is where they differ. A holding with no bytes is the second.
    test "a holding with no bytes states the absence of its text in words",
         %{conn: conn} do
      letter = named("A letter", "document")

      {:ok, _live, html} = live(conn, ~p"/works/#{letter}/read")

      assert html =~ ~s|id="reader-absence"|
      assert html =~ "No text is held for this."
      refute html =~ ~s|id="reader-position"|
    end

    # A text a tool could not read says why, in the words the findings list uses, so a
    # person can tell a file in an encoding nothing reads from a tool that stopped.
    test "a text a tool could not read says why, and what may be done",
         %{conn: conn, inbox: inbox} do
      drop!(inbox, "#{unique_prefix()}/notes.txt", <<0xFF, 0xFE, 0x41, 0x00, 0xC3>>)
      [id] = inbox |> acquire_settled!(@t0) |> acquired()
      place_all!(inbox)
      Normalize.normalize_due(fn _class -> nil end)
      notes = id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()

      assert {:error, "text_is_not_utf8", _detail} =
               Generate.run(manifestation_of(notes), Reading.profile())

      {:ok, live, _html} = live(conn, ~p"/works/#{notes}/read")

      assert has_element?(live, "#reader-absence", "No text could be read from this file.")

      assert has_element?(
               live,
               "#reader-absence-why",
               "not written in the character encoding this library reads"
             )

      assert has_element?(live, "#reader-absence-remedy", "not made again until this is cleared")
    end
  end

  describe "§12.1. A reading is presented with the chapters its container states" do
    test "the chapters are listed in reading order, as the container named them",
         %{conn: conn, inbox: inbox} do
      book =
        a_reading(inbox,
          chapters: [{"The Shadow", {0, 3_000}}, {"The Loosing", {3_000, 6_000}}]
        )

      {:ok, live, html} = live(conn, ~p"/works/#{book}/play")

      assert html =~ "Audiobook · 2 chapters"
      assert has_element?(live, ~s|#listening-chapters button[phx-value-index="0"]|, "The Shadow")

      assert has_element?(
               live,
               ~s|#listening-chapters button[phx-value-index="1"]|,
               "The Loosing"
             )
    end

    # Placement records what the container declared and nothing else, so a reading that
    # declares none has none — and the parts a reading in several files is carried by are
    # where the bytes are, not divisions anybody made.
    test "a reading whose container states no chapters says so", %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil)

      {:ok, _live, html} = live(conn, ~p"/works/#{book}/play")

      assert html =~ ~s|id="listening-chapters-absent"|
      assert html =~ "It states no chapters, so none are listed."
      assert html =~ "None stated"
      refute html =~ ~s|id="listening-chapters"|
    end

    test "a reading in several files says how many, in words", %{conn: conn, inbox: inbox} do
      book = a_reading_in_files(inbox, 2)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-held-in", "Two files, played as one")

      assert has_element?(
               live,
               "#listening-chapters-absent",
               "The two files are where the bytes are"
             )
    end

    # Pressing a chapter is asking to be taken there, which the player does by being told
    # where to be rather than by a report of having reached it: §13.2's thresholds would
    # discard a position at the beginning of the first chapter.
    test "pressing a chapter starts the reading and takes the player there",
         %{conn: conn, inbox: inbox} do
      book =
        a_reading(inbox,
          chapters: [{"The Shadow", {0, 3_000}}, {"The Loosing", {3_000, 6_000}}]
        )

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      live |> element(~s|#listening-chapters button[phx-value-index="1"]|) |> render_click()

      assert live |> find_live_child("transport-live") |> render() =~ ~s|data-position="3000"|
    end

    # The transport moves through a reading the way the reading is divided: previous and
    # next by chapter, where each begins marked on the bar, and which one is playing said
    # beneath the name.
    test "the transport steps a reading by chapter and says which it is in",
         %{conn: conn, inbox: inbox} do
      book =
        a_reading(inbox,
          chapters: [{"The Shadow", {0, 3_000}}, {"The Loosing", {3_000, 6_000}}]
        )

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-start") |> render_click()

      player = find_live_child(live, "transport-live")

      assert has_element?(
               player,
               "#transport-chapter",
               "Chapter #{isolated("The Shadow")}, 1 of 2"
             )

      assert has_element?(
               player,
               ~s|#transport-previous[data-chapter="previous"][disabled]|,
               ""
             )

      assert has_element?(player, ~s|#transport-next[data-chapter="next"]|)
      refute has_element?(player, "#transport-next[disabled]")
      assert has_element?(player, ~s|#transport-next[aria-label="The chapter after this one"]|)
      assert render(player) =~ ~r/style="left: [\d.]+%"/

      assert has_element?(
               player,
               ~s|#transport-position[aria-valuetext$=", in chapter #{isolated("The Shadow")}"]|
             )

      live |> element(~s|#listening-chapters button[phx-value-index="1"]|) |> render_click()

      assert has_element?(
               player,
               "#transport-chapter",
               "Chapter #{isolated("The Loosing")}, 2 of 2"
             )

      assert has_element?(player, "#transport-next[disabled]")
      refute has_element?(player, "#transport-previous[disabled]")
    end

    # §12.3: spoken word is given a speed, chosen without dragging, and it is the person's
    # own — so it is held, and the next time anything is read to them it is read at it.
    test "a reading is played at the speed its listener chose, and keeps it",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-start") |> render_click()

      player = find_live_child(live, "transport-live")

      # A.2.7: native radios, not buttons given a role.
      assert has_element?(player, ~s|#transport-speed input[type="radio"][name="speed"]|)
      refute has_element?(player, ~s|#transport-speed [role="radio"]|)
      assert has_element?(player, ~s|#transport-speed-1[checked]|)
      assert has_element?(player, ~s|#transport-medium[data-speed="1"]|)

      player |> form("#transport-speed", %{"speed" => "1.5"}) |> render_change()

      assert has_element?(player, ~s|#transport-speed-1-5[checked]|)
      refute has_element?(player, ~s|#transport-speed-1[checked]|)
      assert has_element?(player, ~s|#transport-medium[data-speed="1.5"]|)

      {:ok, again, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(
               find_live_child(again, "transport-live"),
               ~s|#transport-medium[data-speed="1.5"]|
             )
    end

    test "who the reading credits is said in the role each is credited in",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert credit_line(live) =~ "Written by Ursula K. Le Guin · Read by Rob Inglis"
      assert has_element?(live, ~s|#listening-said a[href^="/artists/"]|, "Ursula K. Le Guin")
      assert has_element?(live, ~s|#listening-said a[href^="/artists/"]|, "Rob Inglis")
    end

    # Someone reading their own book is one fact, not two lines naming them twice.
    test "a reading its author reads is said to be written and read by them",
         %{conn: conn, inbox: inbox} do
      book =
        a_reading(inbox,
          chapters: nil,
          tags: %{"artist" => "Ursula K. Le Guin", "composer" => "Ursula K. Le Guin"}
        )

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert credit_line(live) =~ "Written and read by Ursula K. Le Guin"
      refute credit_line(live) =~ "Read by"
    end

    # LRM-R7: a reading is issued by its publisher, which its files' tags name and the line
    # beneath its name says before when it was issued.
    test "the publisher its files name is said beside who wrote and read it",
         %{conn: conn, inbox: inbox} do
      book =
        a_reading(inbox,
          chapters: nil,
          tags: %{
            "artist" => "Ursula K. Le Guin",
            "composer" => "Rob Inglis",
            "publisher" => "Recorded Books"
          }
        )

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert credit_line(live) =~ "Read by Rob Inglis · #{isolated("Recorded Books")}"

      # §15.3: the line says where each thing it shows came from, the publisher among them.
      assert has_element?(
               live,
               "#listening-stated",
               "The name, who wrote it, who read it and who published it as the file's tags state them"
             )
    end

    # §12.3: a control states the action it will perform, so while the reading plays its
    # primary action is to pause it, and pausing it from the page pauses the player.
    test "while the reading plays its primary action pauses it", %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-start") |> render_click()
      player = find_live_child(live, "transport-live")

      # The player takes the queue moving and then says what it is sounding, so it is
      # rendered first: its messages are handled in the order they arrived.
      _ = render(player)

      assert has_element?(live, ~s|#listening-start[aria-label="Pause"]|, "Pause")

      live |> element("#listening-start") |> render_click()
      _ = render(player)

      assert has_element?(player, ~s|button[aria-label="Play"][phx-click="transport-play"]|)
      assert has_element?(live, ~s|#listening-start[phx-click="play-entry"]|, "Play")
    end

    # Resume is the primary action once there is somewhere to resume from, and its name
    # carries where that is; the beginning is the one alternative.
    test "a reading begun is resumed from where its listener stopped, on this browser",
         %{conn: conn, inbox: inbox} do
      book =
        a_reading(inbox,
          chapters: [{"The Shadow", {0, 3_000}}, {"The Loosing", {3_000, 6_000}}]
        )

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-start", "Play")
      refute has_element?(live, "#listening-from-start")

      live |> element("#listening-start") |> render_click()

      # Paused, since a reading that is playing is paused from here rather than resumed.
      live
      |> find_live_child("transport-live")
      |> element(~s|#transport-play[aria-label="Pause"]|)
      |> render_click()

      # §13.2's thresholds keep a reading this short from being resumable at all, so the
      # position its listener holds is written as a report would have left it.
      [queue] = Repo.all(Pluteus.Consumption.PlayQueue)

      Repo.insert!(%Pluteus.Events.ResumePosition{
        principal_id: queue.principal_id,
        device_id: queue.changed_by_device_id,
        res_id: manifestation_of(book),
        position: 4_000,
        unit: :millisecond,
        reported_at: DateTime.utc_now(),
        sequence: 1,
        playing: false
      })

      # Opened again in the same browser, which is the device the position came from.
      render_patch(live, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-start", "Resume")
      assert has_element?(live, ~s|#listening-start[aria-label="Resume from 4 seconds"]|)
      assert has_element?(live, "#listening-from-start", "From the beginning")
      assert has_element?(live, "#listening-stopped", "in chapter #{isolated("The Loosing")}")
      assert has_element?(live, "#listening-stopped", "on this browser")

      # A day is said with its year, as every other day on a surface is.
      assert has_element?(
               live,
               "#listening-stopped",
               "on #{Calendar.strftime(Date.utc_today(), "%-d %B %Y")}"
             )

      assert has_element?(
               live,
               ~s|#listening-chapters button[aria-current="true"]|,
               "The Loosing"
             )

      # Opened in another browser, which says where the position came from by the label
      # that browser was enrolled under.
      label = Repo.get!(Pluteus.Principals.Device, queue.changed_by_device_id).label
      {:ok, elsewhere, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(elsewhere, "#listening-stopped", "on #{label}")
    end

    test "what the bytes are held as and in, and where the chapters come from, are said",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: [{"The Shadow", {0, 3_000}}])

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-held-as", "kbps")
      assert has_element?(live, "#listening-held-in", "One ")
      assert has_element?(live, "#listening-chapters-from", "The file's own chapter marks")
    end

    # A reading held with no cover beside it is known by the picture its file carries, and
    # says that is where its cover came from. The width drawn is made before the page is,
    # because an image answering that it is still being made would be drawn broken.
    test "the picture its file carries is its cover, and is said to be",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil, art: true)
      borne = manifestation_of(book)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(
               live,
               ~s|img#listening-cover[src="/manifestations/#{borne}/presentation/image-640"]|
             )

      assert has_element?(
               live,
               ~s|#listening-cover[alt="The cover of #{isolated("A Wizard of Earthsea")}, from the picture embedded in the file"]|
             )

      assert has_element?(live, "#listening-cover-from", "Cover from the file's own picture")

      made = Presentation.get(borne, "image-640")
      on_exit(fn -> Storage.delete(made.location) end)

      assert {made.width, made.height} == {64, 48}
      assert has_element?(live, ~s|#listening-cover[style="aspect-ratio: 1.3333"]|)
    end

    test "a reading whose file carries no picture says its cover is not held",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-cover", "Cover art not held")
      refute has_element?(live, "#listening-cover-from")
    end

    # The transport is known by the cover the holding's own page is known by, so a reading
    # whose cover is its file's picture is not drawn as its glyph while it plays. Its own
    # width is being made when it starts, which it says, and it draws the picture once
    # that width is made.
    test "the transport shows the picture its file carries while it plays",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil, art: true)
      borne = manifestation_of(book)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      made = Presentation.get(borne, "image-640")
      on_exit(fn -> Storage.delete(made.location) end)

      live |> element("#listening-start") |> render_click()
      transport = find_live_child(live, "transport-live")

      assert has_element?(
               transport,
               ~s|#transport-cover-absent[data-state="not_yet_examined"]|
             )

      refute has_element?(transport, "img#transport-cover")

      :ok = perform_job(GeneratePresentationAsset, %{subject_id: borne, profile: "image-320"})
      small = Presentation.get(borne, "image-320")
      on_exit(fn -> Storage.delete(small.location) end)

      assert has_element?(
               transport,
               ~s|img#transport-cover[src="/manifestations/#{borne}/presentation/image-320"]|
             )

      refute has_element?(transport, "#transport-cover-absent")
    end

    # §8.5 keeps the model's own vocabulary off a surface, and a role with no words for it
    # would reach a person as the column's value.
    test "every role a credit may be in is said in words" do
      for role <- Credit.roles() do
        assert is_binary(Listen.in_role(role)), "#{role} is a credit role nothing says"
      end
    end
  end

  describe "§15.1, §15.2. A reading is corrected where what it says is shown" do
    setup %{inbox: inbox} do
      %{book: a_reading(inbox, chapters: nil)}
    end

    defp corrected_today, do: Calendar.strftime(Date.utc_today(), "%-d %B %Y")

    # §5.3: the line says in words what it does not hold, in the place it would have gone,
    # so a publisher the tags never named is not a gap that reads as a failure to render.
    test "what the tags state none of is said as unknown on the line",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(
               live,
               "#listening-said #listening-issuer-absent",
               "Publisher: unknown — a source was consulted and stated none"
             )

      assert has_element?(
               live,
               "#listening-said #listening-issued-absent",
               "Date: unknown — a source was consulted and stated none"
             )

      assert has_element?(live, "#listening-issuer-absent svg")
      refute has_element?(live, "#listening-credits-absent")
    end

    # §5.2: the state is the record's, so a person's assertion about the field is what the
    # line says, not the tags' silence beneath it.
    test "a date a person looked for and did not find is said so on the line",
         %{conn: conn, book: book} do
      {:ok, member} = Principals.create_principal(%{role: "member"})

      {:ok, _assertion} =
        Annotations.annotate(%{
          target_id: book,
          body_type: Annotation.absence(),
          body: %{"field" => "time_span", "assertion" => "sought_not_found"},
          principal_id: member.id
        })

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-issued-absent", "Date: looked for and not found")
      refute has_element?(live, "#listening-issued-absent", "unknown")
    end

    test "Not right? opens each value the line shows, as the tags state it",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      live |> element("#listening-not-right") |> render_click()

      assert has_element?(live, ~s|#listening-correct-name[value="A Wizard of Earthsea"]|)

      assert has_element?(
               live,
               ~s|button[aria-label="Take #{isolated("Ursula K. Le Guin")} off who wrote it"]|
             )

      assert has_element?(
               live,
               ~s|button[aria-label="Take #{isolated("Rob Inglis")} off who read it"]|
             )

      assert has_element?(live, "#listening-correct-author-from", "As the file's tags state them")
      assert has_element?(live, "#listening-correct-issuer-from", "The file's tags name nobody")
      assert has_element?(live, "#listening-correct-issued-from", "The file's tags state none")
      refute has_element?(live, "#listening-not-right")
    end

    test "someone taken off and someone new added is recorded, said and acknowledged",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()

      live
      |> element(~s|button[aria-label="Take #{isolated("Ursula K. Le Guin")} off who wrote it"]|)
      |> render_click()

      live
      |> form("#listening-correcting", %{"find" => %{"author" => "Ursula Le Guin"}})
      |> render_change(%{"_target" => ["find", "author"]})

      assert has_element?(
               live,
               "#listening-correct-author-from",
               "Changed here: #{isolated("Ursula K. Le Guin")} taken off. The file's tags name one."
             )

      assert has_element?(
               live,
               "#listening-found-author",
               "Nobody here is known by that name. The down arrow reaches adding them as someone new."
             )

      live
      |> element(
        "#listening-offer-author-new-ursula-le-guin",
        "Add “#{isolated("Ursula Le Guin")}” as someone new"
      )
      |> render_click()

      live |> form("#listening-correcting") |> render_submit()

      assert credit_line(live) =~ "Written by Ursula Le Guin · Read by Rob Inglis"

      assert has_element?(
               live,
               "#listening-stated",
               "Who wrote it as corrected here on #{corrected_today()}; the name and who read it as the file's tags state them"
             )

      assert has_element?(
               live,
               "#listening-recorded",
               "Recorded who wrote it. The file's tags are kept as they were."
             )
    end

    test "someone already known is offered with how much they are credited on",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()

      live
      |> form("#listening-correcting", %{"find" => %{"narrator" => "inglis"}})
      |> render_change(%{"_target" => ["find", "narrator"]})

      # A.2.7: what was found is a native button each, not an element given a role, so
      # forced colours map it and real focus reaches it.
      assert has_element?(live, "#listening-offers-narrator button[data-offer]", "Rob Inglis")

      assert has_element?(
               live,
               "#listening-offers-narrator button[data-offer]",
               "Credited on 1 holding here"
             )

      refute has_element?(live, "#listening-correcting [role=option]")
      refute has_element?(live, "#listening-correcting [role=listbox]")

      # §17.7: said through the shell's region, which exists before the form does, and
      # written beneath the field for whoever reads it there. "inglis" names nobody exactly,
      # so the list also offers it as someone new, and the words say both.
      found =
        "One found here, then a way to add the name as someone new. The down arrow reaches them."

      assert has_element?(live, "#shell-announcement", found)
      refute has_element?(live, "#listening-correcting [role=status]")
      assert has_element?(live, "#listening-found-narrator [data-found-words]", found)

      assert has_element?(
               live,
               ~s|#listening-find-narrator[aria-describedby="listening-found-narrator"]|
             )
    end

    test "a corrected field says when, and puts back what the tags say",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()
      live |> form("#listening-correcting", %{"issued" => "1968-11"}) |> render_submit()

      assert credit_line(live) =~ "1968"

      live |> element("#listening-not-right") |> render_click()

      assert has_element?(
               live,
               "#listening-correct-issued-from",
               "Corrected on #{corrected_today()}"
             )

      live |> element("#listening-put-back-issued") |> render_click()

      refute credit_line(live) =~ "1968"
      assert has_element?(live, "#listening-recorded", "Put back what the tags say of the date.")

      # The tags state no date, so the line says nothing of one being as they state it.
      assert has_element?(
               live,
               "#listening-stated",
               "The name, who wrote it and who read it as the file's tags state them"
             )
    end

    test "a date in no form a date takes is refused beside it, and nothing is recorded",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()
      live |> form("#listening-correcting", %{"issued" => "November 1968"}) |> render_submit()

      assert has_element?(
               live,
               "#listening-correct-issued-refused",
               "Write the date as a year, a month or a day, such as 1987-06-14."
             )

      assert has_element?(live, ~s|#listening-correct-issued[aria-invalid="true"]|)

      assert has_element?(
               live,
               ~s|#listening-correct-issued[aria-describedby~="listening-correct-issued-refused"]|
             )

      assert has_element?(
               live,
               "#shell-announcement",
               "Nothing was recorded. Write the date as a year, a month or a day"
             )

      refute has_element?(live, "#listening-recorded")
    end

    test "recording what it already says records nothing, and says so",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()
      live |> form("#listening-correcting") |> render_submit()

      assert has_element?(live, "#listening-recorded", "Nothing differs from what it says now.")
    end

    test "an agent the list did not offer is refused, not recorded", %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()

      Process.flag(:trap_exit, true)

      assert {{%RuntimeError{message: message}, _stack}, _call} =
               catch_exit(
                 render_click(live, "draft-add", %{
                   "field" => "author",
                   "id" => Ecto.UUID.generate()
                 })
               )

      assert message =~ "was not offered as author"
    end
  end

  describe "§8.4, §12.1. A release is presented as its bands, over the transport" do
    setup do
      library = Pluteus.MusicFixtures.library!()
      album = library.albums["01 So What.flac"]

      %{library: library, album: album, release: Catalog.work_of(album)}
    end

    test "it says what it is, who made it, and its tracks as the medium numbers them",
         %{conn: conn, library: library, release: release} do
      {:ok, live, html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(live, "#release-name", "Kind of Blue")
      assert html =~ "Release · 2 tracks"

      assert has_element?(
               live,
               ~s|#release-said a[href$="/#{library.artist_id}"]|,
               library.artist
             )

      so_what = library.songs["01 So What.flac"]
      freddie = library.songs["02 Freddie.flac"]

      assert live |> element("#release-track-#{so_what}") |> render() =~ ~r|>\s*1\s*<|
      assert live |> element("#release-track-#{freddie}") |> render() =~ ~r|>\s*2\s*<|
      assert has_element?(live, "#release-tracks", "one medium, positions from each file's tags")
    end

    # The width the band draws is asked for by the page, which says it is being made until
    # it is, and draws it once it is made.
    test "the cover held for it is its picture", %{conn: conn, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(
               live,
               ~s|#release-cover #release-cover-image-absent[data-state="not_yet_examined"]|
             )

      refute has_element?(live, "img#release-cover-image")

      assert [%{args: %{"subject_id" => cover, "profile" => "image-640"} = args}] =
               all_enqueued(worker: GeneratePresentationAsset, args: %{profile: "image-640"})

      :ok = perform_job(GeneratePresentationAsset, args)
      made = Presentation.get(cover, "image-640")
      on_exit(fn -> Storage.delete(made.location) end)

      assert has_element?(
               live,
               ~s|img#release-cover-image[src="/manifestations/#{cover}/presentation/image-640"]|
             )

      refute has_element?(live, "#release-cover-image-absent")
    end

    # §5.3: what nothing has established is said in words in the value's place. Matching
    # has not keyed this release, which is a different fact from one it found in nothing.
    test "what its bytes are held as is said, and a match nobody has made is said as that",
         %{conn: conn, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(live, "#release-facts", "FLAC")
      assert has_element?(live, "#release-facts", "not yet examined")
    end

    test "who issued it and what it was ripped from are said, with where that came from",
         %{conn: conn, library: library, release: release} do
      album = library.albums["01 So What.flac"]
      [%{part_id: medium}] = Catalog.parts_of(album)

      Pluteus.Actor.as(Principals.system!().id, fn ->
        {:ok, %{res: label}} =
          Catalog.create_named_res(:collective_agent, %{
            nomen_string: "Columbia",
            provenance: :automatic
          })

        {:ok, _} = Catalog.associate(album, label.id, "issued-by", :automatic)

        {:ok, _} =
          Catalog.categorize(medium, Pluteus.Ingest.Registry.carrier_scheme(), "CD", :automatic)
      end)

      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(live, "#release-said", "Columbia")

      assert has_element?(
               live,
               "#release-stated",
               "The label and the date as the files' tags state them"
             )

      assert has_element?(live, "#release-facts", "Ripped from")
      assert has_element?(live, "#release-facts", "CD")
    end

    test "the year it was issued is said, as its songs and its tile say it",
         %{conn: conn, release: release} do
      # The fixture's tracks state the day they were issued.
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(live, "#release-said", "1959")
      refute has_element?(live, "#release-said", ~r/1959-\d/)
    end

    # §16.3: bytes nobody has checked are not drawn as sound.
    test "bytes nobody has checked are unverified, and checked ones say when",
         %{conn: conn, library: library, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(live, "#release-standing", "Unverified")

      for song <-
            Pluteus.Music.album(library.albums["01 So What.flac"], %Pluteus.Catalog.Profile{}).songs do
        {:ok, _} = Pluteus.Assets.verify(song.original.id)
      end

      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(live, "#release-standing", "Verified")
      assert has_element?(live, "#release-standing", "today")
    end

    test "pressing a track plays it, from the release", %{
      conn: conn,
      library: library,
      release: release
    } do
      freddie = library.songs["02 Freddie.flac"]

      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      live |> element("#release-track-#{freddie}") |> render_click()

      assert has_element?(live, ~s|#release-track-#{freddie}[aria-current="true"]|)
      assert live |> find_live_child("transport-live") |> render() =~ "Freddie Freeloader"
    end

    # §12.3: queueing is not starting, so nothing becomes current.
    test "Queue puts its tracks in the queue without playing them",
         %{conn: conn, library: library, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      live |> element("#release-queue") |> render_click()

      [queue] = Pluteus.Consumption.PlayQueue |> Repo.all() |> Repo.preload(:entries)

      assert queue.current_index == nil

      assert queue.entries |> Enum.sort_by(& &1.position) |> Enum.map(& &1.res_id) ==
               [library.songs["01 So What.flac"], library.songs["02 Freddie.flac"]]
    end

    # §15.1: a value is correctable where it is shown, and the correction is acknowledged.
    test "a name that is not right is replaced by the household's own, where it is shown",
         %{conn: conn, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      corrected(live, %{"name" => "Kind of Blue (Legacy Edition)"})

      assert has_element?(live, "#release-name", "Kind of Blue (Legacy Edition)")

      assert has_element?(
               live,
               "#release-recorded",
               "Recorded the name. The files' tags are kept as they were."
             )

      assert has_element?(live, "#release-stated", "The name as corrected here on ")

      {:ok, again, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(again, "#release-name", "Kind of Blue (Legacy Edition)")
    end

    # The household's name is one name: correcting it again replaces it rather than adding
    # a second that the first outranks.
    test "a name corrected twice is known by the second", %{conn: conn, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      for name <- ["Kind of Blue (Legacy Edition)", "Kind of Blue"] do
        corrected(live, %{"name" => name})
      end

      {:ok, again, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(again, "#release-name", "Kind of Blue")
      refute has_element?(again, "#release-name", "Legacy Edition")
    end

    test "the date is corrected where it is shown, and put back to what the tags say",
         %{conn: conn, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      corrected(live, %{"issued" => "1997-03-04"})

      assert has_element?(live, "#release-said", "1997")
      refute has_element?(live, "#release-said", "1959")
      assert has_element?(live, "#release-stated", "The date as corrected here on ")

      live |> element("#release-not-right") |> render_click()
      live |> element("#release-put-back-issued") |> render_click()

      assert has_element?(live, "#release-said", "1959")
      assert has_element?(live, "#release-recorded", "Put back what the tags say of the date.")
    end

    # The label is found among the labels known here, or named as one of its own, as a
    # reading's publisher is.
    test "the label is corrected by finding one known here or naming a new one",
         %{conn: conn, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      live |> element("#release-not-right") |> render_click()

      assert has_element?(live, "#release-correct-issuer legend", "Label")

      live
      |> form("#release-correcting", %{"find" => %{"issuer" => "Blue Note"}})
      |> render_change(%{"_target" => ["find", "issuer"]})

      assert has_element?(
               live,
               "#release-found-issuer",
               "No label here is known by that name."
             )

      live |> element("#release-offer-issuer-new-blue-note") |> render_click()
      live |> form("#release-correcting") |> render_submit()

      assert has_element?(live, "#release-said", isolated("Blue Note"))
      assert has_element?(live, "#release-recorded", "Recorded the label.")
    end

    # A release held as a file per track carries its date on each track, and tracks that
    # state different dates leave no one date for the field to begin from.
    test "tracks stating different dates are said beneath the date, and none is chosen",
         %{conn: conn, library: library, release: release} do
      freddie = library.songs["02 Freddie.flac"]
      dated = Refinements.name!("time-of-publication-or-manufacture")

      Pluteus.Actor.as(Principals.system!().id, fn ->
        {_count, _} =
          Repo.delete_all(
            from a in Association,
              where: a.subject_id == ^freddie and a.refinement == ^dated
          )

        {:ok, _} =
          Catalog.associate(freddie, Place.time_span_for("1958-11-30"), dated, :automatic)
      end)

      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")
      live |> element("#release-not-right") |> render_click()

      assert has_element?(live, ~s|#release-correct-issued[value=""]|)
      assert has_element?(live, "#release-correct-issued-from", "The files' tags state two: ")
    end
  end

  # Opens a release's correction, changes what is given, and records it.
  defp corrected(live, changes) do
    live |> element("#release-not-right") |> render_click()
    live |> form("#release-correcting", changes) |> render_submit()
  end

  describe "§12.1, §12.3. A container of pages is read one page at a time" do
    test "the position runs over the pages placement counted, not the pages made",
         %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 3)

      {:ok, live, html} = live(conn, ~p"/works/#{comic}/read")

      assert html =~ "Page 1 of 3"
      assert has_element?(live, "#page-position")
    end

    test "turning the page moves the position", %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 3)

      {:ok, live, _html} = live(conn, ~p"/works/#{comic}/read")

      live |> element(~s|#page-position button[phx-value-to="1"]|) |> render_click()

      assert has_element?(live, "#page-position", "Page 2 of 3")
    end

    # A page past the end is the end, as a position past the end of a publication is.
    test "a page outside the issue is clamped to it", %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 3)

      {:ok, live, _html} = live(conn, ~p"/works/#{comic}/read")

      live |> element("#page-at") |> render_change(%{"to" => "40"})

      assert has_element?(live, "#page-position", "Page 3 of 3")
    end

    # Nothing counted the pages, so §12.3 has nowhere to put a position: the slider would
    # run over a figure this deployment made up.
    test "a holding whose pages nothing counted has no page to turn to", %{conn: conn} do
      issue = named("An issue", "comic_issue")

      {:ok, _live, html} = live(conn, ~p"/works/#{issue}/read")

      assert html =~ ~s|id="page-absence"|
      assert html =~ "Nothing has counted the pages of this"
      refute html =~ ~s|id="page-position"|
    end
  end

  describe "§11.2, §11.6. A page absent is a state, inside the box kept for it" do
    test "a page nothing has made yet says so, and the box is the category's ratio",
         %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 2)

      {:ok, _live, html} = live(conn, ~p"/works/#{comic}/read")

      assert html =~ ~s|id="page-absent"|
      assert html =~ "This page is being made."
      assert html =~ "aspect-ratio: 0.6471"
      assert html =~ "Page 1 of 2"
    end

    # The widths of one page are not the shape of the holding: an archive has no one
    # shape, so what reserves the box is what the page itself was measured at.
    test "a page that has been made is shown at its own shape, at every width held",
         %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 2)
      subject = manifestation_of(comic)

      {:ok, made} = Generate.run(subject, "image-160", 0)
      on_exit(fn -> Storage.delete(made.location) end)

      {:ok, _live, html} = live(conn, ~p"/works/#{comic}/read")

      assert html =~ ~s|id="page-image"|
      assert html =~ "presentation/image-160/0 #{made.width}w"
      assert html =~ "aspect-ratio: #{Geometry.ratio(made.width, made.height)}"
      refute html =~ "aspect-ratio: 0.6471"
    end

    # The page arrives on its own: the surface asked for it, looked again and drew it,
    # because an image element has no way to ask a second time for itself.
    test "a page made while the surface is open is drawn when it arrives",
         %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 2)

      {:ok, live, html} = live(conn, ~p"/works/#{comic}/read")

      assert html =~ "This page is being made."

      {:ok, made} = Generate.run(manifestation_of(comic), "image-160", 0)
      on_exit(fn -> Storage.delete(made.location) end)

      send(live.pid, :page_again)

      assert render(live) =~ ~s|id="page-image"|
    end

    # A page offered at a width that is not there would draw nothing where a browser
    # chose it, so the set a browser chooses from is the set that is held.
    test "a width nothing has made is not offered", %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 2)

      {:ok, made} = Generate.run(manifestation_of(comic), "image-160", 0)
      on_exit(fn -> Storage.delete(made.location) end)

      {:ok, _live, html} = live(conn, ~p"/works/#{comic}/read")

      refute html =~ "presentation/image-2048/0"
    end

    # §5.2 distinguishes a page nobody has made from one a tool tried and could not, and
    # the second is not asked for again: the same entry at the same version answers the
    # same way, and the finding is what a person clears to say try once more.
    test "a page a tool could not read says so, and is not asked for again",
         %{conn: conn, inbox: inbox} do
      comic =
        a_comic(inbox, [
          {"page-1.png", comic_page(1)},
          {"page-2.png", "this is not a picture"}
        ])

      subject = manifestation_of(comic)

      assert {:error, "derivative_not_generated", _detail} = Generate.run(subject, "image-160", 1)

      {:ok, live, _html} = live(conn, ~p"/works/#{comic}/read")

      live |> element(~s|#page-position button[phx-value-to="1"]|) |> render_click()
      html = render(live)

      assert html =~ "This page could not be read from the file."
      assert has_element?(live, "#page-absent-why", "The image tool stopped with an error")
      assert has_element?(live, "#page-absent-remedy", "not made again until this is cleared")
      assert html =~ "Page 2 of 2"
      assert Paging.ask(subject, 1) == :attempted_failed
    end
  end

  describe "A.3.6, §14.5. How a person is read to is theirs alone" do
    test "a setting pressed is kept, and nobody else is set by it",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, html} = live(conn, ~p"/works/#{book}/read")

      assert html =~ "font-family: var(--font-serif);"

      live
      |> element(~s|#reading-preferences button[phx-value-key="reading_face"]|, "Sans")
      |> render_click()

      assert render(live) =~ "font-family: var(--font-sans);"

      # A second member on the same holding is read to as they asked, which is what
      # §14.5 means by a preference not being visible to another.
      another = build_conn() |> through_proxy(a_subject("marie")) |> on_a_surface()

      {:ok, _live, theirs} = live(another, ~p"/works/#{book}/read")

      assert theirs =~ "font-family: var(--font-serif);"
    end

    test "every property the registry carries is offered", %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")

      for key <- PluteusWeb.Surfaces.Reading.keys() do
        assert has_element?(live, ~s|#reading-preferences [phx-value-key="#{key}"]|) or
                 has_element?(live, ~s|#preference-#{key}|),
               "#{key} is a reading preference and nothing offers it"
      end
    end

    # A.3.4 sets the measure at 55ch, and a ch is not a character: the measure is said as
    # what it is and as the prose it holds in the face chosen.
    test "the measure is 55 ch, said with the characters of prose it holds in the face",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")

      said = "55 ch, about 62 characters of prose"
      assert has_element?(live, ~s|#preference-reading_measure[aria-valuetext="#{said}"]|)
      assert has_element?(live, "#preference-reading_measure-said", said)

      live |> element("#preference-reading_face-sans") |> render_click()

      assert has_element?(
               live,
               "#preference-reading_measure-said",
               "55 ch, about 71 characters of prose"
             )
    end

    # §17.5: a range has a path that is not dragging. Each step is the registry's, counted
    # so a step of 0.05 from 1.55 lands on 1.6, and a step past a bound is unavailable.
    test "each quantity steps either way by the registry's step, to its bounds",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")

      assert has_element?(live, ~s|#preference-reading_line_height-less[value="1.5"]|)
      assert has_element?(live, ~s|#preference-reading_line_height-more[value="1.6"]|)

      live |> element("#preference-reading_measure-more") |> render_click()
      assert has_element?(live, ~s|#preference-reading_measure[value="56"]|)

      render_click(live, "prefer", %{"key" => "reading_measure", "value" => "90"})

      assert has_element?(live, "#preference-reading_measure-more[disabled]")
      assert has_element?(live, ~s|#preference-reading_measure-less[value="89"]|)
    end
  end

  describe "A surface that takes the width gives it back when asked" do
    test "the rail opens collapsed on a player and reopens on a press",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, ~s|button[phx-click="rail-toggle"][aria-expanded="false"]|)

      live |> element(~s|button[phx-click="rail-toggle"]|) |> render_click()

      assert has_element?(live, ~s|button[phx-click="rail-toggle"][aria-expanded="true"]|)
    end

    # The queue's player and the surface's medium would otherwise run at once.
    test "a surface holding its own medium carries no queue player",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      refute html =~ ~s|id="transport-live"|
    end

    # Music is the other way about: the surface starts the queue and the chrome's
    # transport carries it, which is what lets audio outlive moving to another surface.
    test "a surface that starts the queue carries the player that outlives it",
         %{conn: conn} do
      song = named("A song", "music_recording")

      {:ok, _live, html} = live(conn, ~p"/works/#{song}/play")

      assert html =~ ~s|id="transport-live"|
    end
  end

  # Placed and normalized, so there is a master to play from: the surface reads the
  # tracks off the bytes, and bytes nothing has normalized are refused before it looks.
  defp a_film(inbox, opts \\ []) do
    drop!(inbox, "home video/#{unique_prefix()}/duck.mkv", media!(:film, opts))

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    Place.place_due(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  # Placed, probed and normalized, so the surface meets a holding whose reading states no
  # duration. Normalized because playback refuses bytes nothing has adopted a master for
  # before it ever asks how long they are, which is what made an earlier version of this
  # test pass against the defect it was written for.
  defp a_photograph(inbox) do
    drop!(inbox, "photos/#{unique_prefix()}/IMG_0001.png", media!(:png))

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  # Two pages of a publication, which is what makes a division a division: the text is
  # read out of the file and the form feed between the pages is the file's own.
  defp a_book(inbox) do
    drop!(inbox, "#{unique_prefix()}/letters.pdf", two_pages())

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    acquisition = Ingest.get_acquisition!(id)
    manifestation = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
    {:ok, made} = Generate.run(manifestation, Reading.profile())
    on_exit(fn -> Storage.delete(made.location) end)

    Catalog.work_of(acquisition.digital_item_id)
  end

  defp two_pages do
    """
    %PDF-1.4
    1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
    2 0 obj<</Type/Pages/Kids[3 0 R 6 0 R]/Count 2>>endobj
    3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 100]/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>>endobj
    4 0 obj<</Length 60>>stream
    BT /F1 12 Tf 20 50 Td (Dear Ada and Thomas) Tj ET
    endstream
    endobj
    5 0 obj<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>endobj
    6 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 100]/Contents 7 0 R/Resources<</Font<</F1 5 0 R>>>>>>endobj
    7 0 obj<</Length 60>>stream
    BT /F1 12 Tf 20 50 Td (Write when you can) Tj ET
    endstream
    endobj
    trailer<</Root 1 0 R>>
    %%EOF
    """
  end

  defp a_moving_picture(inbox) do
    drop!(inbox, "home video/#{unique_prefix()}/birthday.mkv", media!(:ffv1, duration: 11))

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  # A reading placed and normalized, named and credited the way a published one arrives:
  # the author in `artist`, the narrator in `narratedby`, and the chapters the container
  # declares.
  defp a_reading(inbox, opts) do
    drop!(
      inbox,
      "#{unique_prefix()}/earthsea.m4b",
      # The narrator in `composer`, which is where an MP4 tagger writes one: the muxer
      # carries no field called after the act, and the registry names it among the tags a
      # narrator arrives in.
      reading(
        chapters: opts[:chapters],
        tags: opts[:tags] || %{"artist" => "Ursula K. Le Guin", "composer" => "Rob Inglis"},
        art: opts[:art]
      )
    )

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  # A reading carried by several files, each a numbered part of the one book.
  defp a_reading_in_files(inbox, count) do
    prefix = unique_prefix()

    for number <- 1..count do
      drop!(
        inbox,
        "#{prefix}/#{number}.flac",
        media!(:flac,
          duration: 2,
          tags: %{
            "genre" => "Audiobook",
            "album" => "A Wizard of Earthsea",
            "artist" => "Ursula K. Le Guin",
            "title" => "Part #{number}",
            "track" => "#{number}/#{count}"
          }
        )
      )
    end

    [id | _rest] = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  # A comic archive placed and normalized, so the page reader meets a holding whose pages
  # placement counted from the archive's own entries and whose master a page can be
  # extracted from. Entries may be given outright, so a caller can put something in the
  # archive that an encoder cannot read.
  defp a_comic(inbox, pages) when is_integer(pages) do
    a_comic(inbox, for(n <- 1..pages, do: {"page-#{n}.png", comic_page(n)}))
  end

  defp a_comic(inbox, entries) when is_list(entries) do
    drop!(inbox, "#{unique_prefix()}/Excitebike Weekly 001.cbz", cbz(entries))

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  # The line beneath a reading's name as a person reads it, whatever elements carry it.
  defp credit_line(live) do
    live
    |> element("#listening-said")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.split()
    |> Enum.join(" ")
  end

  defp manifestation_of(work_id) do
    [expression | _rest] = Catalog.expressions_of(work_id)
    [manifestation | _more] = Catalog.manifestations_of(expression.id)

    manifestation.id
  end

  defp named(name, category) do
    {:ok, %{work: work}} = Catalog.create_work(%{nomen_string: name, provenance: :automatic})
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)

    work.id
  end

  # A glyph's first path, which is what tells one drawing from another in rendered markup.
  defp drawing(name) do
    rendered = render_component(&PluteusWeb.Icon.icon/1, name: name)
    [_whole, path] = Regex.run(~r/ d="([^"]+)"/, rendered)

    path
  end
end
