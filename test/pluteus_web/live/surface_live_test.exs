defmodule PluteusWeb.SurfaceLiveTest do
  @moduledoc "A holding on its category's surface: player, viewer, reader and listening."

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
    test "a holding nothing has probed still reserves the category's ratio",
         %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ "aspect-ratio: 1.7778"
    end

    test "a holding with no file says so inside the box it reserved", %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      {:ok, live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-refusal"|
      assert live |> element("#player-refusal p") |> render() =~ ~r|>\s*No file\s*</p>|
    end
  end

  describe "§8.1, §11.3. The player says what it is playing before it plays it" do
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

    test "the player leads to the holding's own page as About", %{conn: conn} do
      film = named("Duck and Cover", "home_video")

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, ~s|#surface-about[href="/works/#{film}"]|, "About")
      refute has_element?(live, "#surface-about", "home video")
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
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, "#player-audio", "Russian")
      assert has_element?(live, "#player-audio", "English")

      assert has_element?(live, "#player-audio", "FLAC")
      assert has_element?(live, "#player-audio", "AAC")
      assert has_element?(live, ~s|#player-audio-2|, "English · Commentary")
      refute has_element?(live, "#player-audio", "flac")

      assert has_element?(live, "#player-audio-1", "FLAC · Mono")
      refute has_element?(live, "#player-audio", "mono")
    end

    test "A.9.3 each picker is a listbox of options, named by its heading, with one tab stop",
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

      assert has_element?(live, ~s|#player-audio-1[tabindex="0"]|)
      assert has_element?(live, ~s|#player-audio-2[tabindex="-1"]|)

      live |> element("#player-audio-2") |> render_click()

      assert has_element?(live, ~s|#player-audio-1[tabindex="-1"]|)
      assert has_element?(live, ~s|#player-audio-2[tabindex="0"][aria-selected="true"]|)
    end

    test "a medium carrying no subtitles says so rather than offering none",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, "#player-subtitles p", "None")
      refute has_element?(live, "#player-subtitles-options")
    end

    test "the picture is a video element pointed at the bytes",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-medium"|
      assert html =~ "<video"
      assert html =~ "/content"
    end

    test "§12.3 the medium carries no second set of controls", %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      refute html =~ ~s|<video id="player-medium" controls|
      assert html =~ ~s|phx-hook="Player"|
    end

    test "A.8.3 mute draws both glyphs, and aria-pressed decides which shows",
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

    test "§11.3 the frames are offered where they are held, and asked for where they are not",
         %{conn: conn, inbox: inbox} do
      film = a_moving_picture(inbox)
      manifestation = manifestation_of(film)

      {:ok, _live, asked} = live(conn, ~p"/works/#{film}/play")

      refute asked =~ ~s|id="player-trickplay"|

      {:ok, made} = Generate.run(manifestation, Registry.trickplay()["name"])
      on_exit(fn -> Storage.delete(made.location) end)

      {:ok, _live, held} = live(conn, ~p"/works/#{film}/play")

      assert held =~ ~s|id="player-trickplay"|
      assert held =~ ~s|data-interval="10000"|
      assert held =~ ~s|data-frame-width="320"|
    end

    test "the surface states what it served, not what will happen",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-delivery"|
      assert html =~ "Served as held"
      assert html =~ "Matroska"
    end

    test "§8.5 A.9.3 a browser that will not play it says so on the surface",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, html} = live(conn, ~p"/works/#{film}/play")

      refute html =~ ~s|id="player-stopped"|

      render_hook(live, "medium-refused", %{"code" => 4, "said" => "unsupported codec"})

      assert render(live) =~ "Format not played by this browser"
      assert render(live) =~ "unsupported codec"

      assert has_element?(live, ~s|#player-stopped[role="alert"]|)
    end

    test "§12.2 spec-01 §8.6 whether subtitles are shown is a third state, and it is kept",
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

      refute has_element?(live, ~s|#player-subtitles [aria-selected="true"]|)
    end

    test "§17.4 a caption is drawn as this principal asked", %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, html} = live(conn, ~p"/works/#{film}/play")

      assert html =~ ~s|id="player-captions"|

      for key <- PluteusWeb.Settings.keys(:captions) do
        assert has_element?(live, ~s|[phx-value-key="#{key}"]|) or
                 has_element?(live, ~s|#preference-#{key}|),
               "#{key} is a caption setting and nothing offers it"
      end
    end

    test "§12.2 choosing a track holds the choice, and holds the other apart from it",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      refute has_element?(live, ~s|#player-audio [aria-selected="true"]|)

      live |> element("#player-audio-2") |> render_click()

      assert has_element?(live, ~s|#player-audio-2[aria-selected="true"]|)

      refute has_element?(live, ~s|#player-subtitles [aria-selected="true"]|)
    end

    test "A.8.3 the track the container marks default is drawn as chosen until another is",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox, audio: [{"rus", "flac", "default"}, {"eng", "aac", "comment"}])

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(
               live,
               ~s|#player-audio-1[aria-selected="true"][tabindex="0"]|,
               "default"
             )

      live |> element("#player-audio-2") |> render_click()

      refute has_element?(live, ~s|#player-audio-1[aria-selected="true"]|)
    end

    test "§17.4 a subtitle track says what kind it is, and that pictures of text cannot be shown",
         %{conn: conn, inbox: inbox} do
      srt = "1\n00:00:00,100 --> 00:00:00,500\nAttention\n"

      film =
        a_film(inbox, subtitles: [{"eng", "hearing_impaired", :pictures}, {"fre", nil, srt}])

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, "#player-subtitles-3", "English · SDH")

      assert has_element?(
               live,
               ~s|#player-subtitles-3[aria-disabled="true"]|,
               "embedded · image-based"
             )

      assert has_element?(
               live,
               "#player-subtitles-4:not([aria-disabled])",
               "French · Kind unknown"
             )

      refute has_element?(live, "#player-subtitles-4", "image-based")
    end

    test "a choice of a selection the player does not draw is refused, not recorded",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      Process.flag(:trap_exit, true)

      {{:function_clause,
        [{PluteusWeb.SurfaceLive, :choices, ["volume", _assigns], _at} | _rest]}, _call} =
        catch_exit(render_click(live, "choose-track", %{"kind" => "volume", "key" => "0"}))
    end

    test "a track the holding has not got is refused", %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      Process.flag(:trap_exit, true)

      {{%RuntimeError{message: "9 is not audio this player offers"}, _stack}, _call} =
        catch_exit(render_click(live, "choose-track", %{"kind" => "audio", "key" => "9"}))
    end
  end

  describe "§12.1, §11.2. A photograph is looked at, and its box is reserved" do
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

    test "a holding nothing has probed still reserves the category's ratio",
         %{conn: conn} do
      photo = named("A photograph", "photograph")

      {:ok, _live, html} = live(conn, ~p"/works/#{photo}/view")

      assert html =~ "aspect-ratio: 1.5"
    end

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

  describe "§12.1, §11.2. A scan is looked at beside its transcript" do
    test "the scan and the text read from it are drawn as each is made, under a way back",
         %{conn: conn, inbox: inbox} do
      scan = a_scan(inbox)
      borne = manifestation_of(scan)

      {:ok, live, _html} = live(conn, ~p"/works/#{scan}/read")

      assert has_element?(live, "#surface-back", "Back")
      assert has_element?(live, "h1", "letter")
      assert has_element?(live, ~s|#viewer-picture-absent[data-state="not_yet_examined"]|)
      assert has_element?(live, "#scan-transcript-heading", "Transcript")
      assert has_element?(live, "#scan-transcript-absence", "not yet examined")

      :ok = perform_job(GeneratePresentationAsset, %{subject_id: borne, profile: "image-2048"})
      picture = Presentation.get(borne, "image-2048")
      on_exit(fn -> Storage.delete(picture.location) end)

      path = "/manifestations/#{borne}/presentation/image-2048"
      assert has_element?(live, ~s|img#viewer-image[src="#{path}"]|)

      :ok =
        perform_job(GeneratePresentationAsset, %{subject_id: borne, profile: Reading.profile()})

      text = Presentation.get(borne, Reading.profile())
      on_exit(fn -> Storage.delete(text.location) end)

      assert has_element?(live, "#scan-transcript-text", "Dear")
      refute has_element?(live, "#scan-transcript-absence")
    end

    test "§11.6 a scan with no file says so of its picture and of its text", %{conn: conn} do
      scan = named("A letter", "scan")

      {:ok, live, _html} = live(conn, ~p"/works/#{scan}/read")

      assert has_element?(live, "#viewer-absent", "No file")
      assert has_element?(live, "#scan-transcript-absence", "not held")
      refute has_element?(live, "#scan-transcript-text")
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
      assert html =~ said(["Michigan", "United States"])
      assert html =~ "Matched automatically"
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
      refute html =~ "Matched automatically"
      refute html =~ "Possibly taken in"
      assert Repo.get!(Candidate, candidate).decision == :place_of_capture

      html = live |> element("#viewer-undo-#{candidate}") |> render_click()

      assert html =~ ~s|id="viewer-place-#{michigan}"|
      assert html =~ "Matched automatically"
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

    test "§5.3 §6.3 a place no name of which this profile may see is still named, not dropped",
         %{conn: conn} do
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
      assert has_element?(live, ~s|label[for="reader-at"]|, "Position")

      live |> element(~s|#reader-position button[phx-value-to="1"]|) |> render_click()

      assert render(live) =~ "Write when you can"
      assert has_element?(live, "#reader-position", "Page 2 of 2")
    end

    test "a position outside the publication is clamped to it", %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")

      live |> element("#reader-at") |> render_change(%{"to" => "40"})

      assert has_element?(live, "#reader-position", "Page 2 of 2")
    end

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

    test "a copy nobody holds is not found", %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      assert_raise PluteusWeb.NotFoundError, ~r/no copy of this is held/, fn ->
        live(conn, ~p"/works/#{book}/read?held=#{Ecto.UUID.generate()}")
      end
    end

    test "§11.6 §5.2 a holding with no bytes states the absence of its text in words",
         %{conn: conn} do
      letter = named("A letter", "document")

      {:ok, live, html} = live(conn, ~p"/works/#{letter}/read")

      assert html =~ ~s|id="reader-absence"|
      assert live |> element("#reader-absence") |> render() =~ ~r|>\s*No text\s*</p>|
      refute html =~ ~s|id="reader-position"|
    end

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

      assert has_element?(live, "#reader-absence", "Text not UTF-8")
      assert has_element?(live, "#reader-absence-why", "No text")
      assert has_element?(live, "#reader-absence-facts dt", "Invalid UTF-8 at byte")
      assert has_element?(live, "#reader-absence-facts dd", "5 bytes")

      assert has_element?(
               live,
               ~s|a#reader-absence-remedy[href="/findings#group-normalize-text_is_not_utf8"]|,
               "Make again"
             )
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

    test "a reading whose container states no chapters says so", %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-chapters-from", "None stated")
      refute has_element?(live, "#listening-chapters")
    end

    test "a reading in several files says how many, in words", %{conn: conn, inbox: inbox} do
      book = a_reading_in_files(inbox, 2)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-held-in", "2 files · played as one")
      refute has_element?(live, "#listening-chapters")
    end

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
      assert has_element?(player, ~s|#transport-next[aria-label="Next chapter"]|)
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

    test "§12.3 A.2.7 a reading is played at the speed its listener chose, and keeps it",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-start") |> render_click()

      player = find_live_child(live, "transport-live")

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

    test "LRM-R7 §15.3 the publisher its files name is said beside who wrote and read it",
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

      assert has_element?(live, "#listening-stated", "From the file's tags")
    end

    test "§12.3 while the reading plays its primary action pauses it", %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-start") |> render_click()
      player = find_live_child(live, "transport-live")

      _ = render(player)

      assert has_element?(live, ~s|#listening-start[aria-label="Pause"]|, "Pause")

      live |> element("#listening-start") |> render_click()
      _ = render(player)

      assert has_element?(player, ~s|button[aria-label="Play"][phx-click="transport-play"]|)
      assert has_element?(live, ~s|#listening-start[phx-click="play-entry"]|, "Play")
    end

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

      live
      |> find_live_child("transport-live")
      |> element(~s|#transport-play[aria-label="Pause"]|)
      |> render_click()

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

      render_patch(live, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-start", "Resume")
      assert has_element?(live, ~s|#listening-start[aria-label="Resume from 4 seconds"]|)
      assert has_element?(live, "#listening-from-start", "From the beginning")
      assert has_element?(live, "#listening-stopped", "in chapter #{isolated("The Loosing")}")
      assert has_element?(live, "#listening-stopped", "on this browser")

      assert has_element?(
               live,
               "#listening-stopped",
               "· #{Calendar.strftime(Date.utc_today(), "%-d %B %Y")} on this browser"
             )

      assert has_element?(
               live,
               ~s|#listening-chapters button[aria-current="true"]|,
               "The Loosing"
             )

      label = Repo.get!(Pluteus.Principals.Device, queue.changed_by_device_id).label
      {:ok, elsewhere, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(elsewhere, "#listening-stopped", "on #{label}")
    end

    test "what the bytes are held as and in, and where the chapters come from, are said",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: [{"The Shadow", {0, 3_000}}])

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-held-as", "kbps")
      assert has_element?(live, "#listening-held-in", "1 file · ")
      assert has_element?(live, "#listening-chapters-from", "From the file")
    end

    test "the picture its file carries is its cover, and is said to be",
         %{conn: conn, inbox: inbox} do
      book = a_reading(inbox, chapters: nil, art: true)
      borne = manifestation_of(book)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(
               live,
               ~s|img#listening-cover[src="/manifestations/#{borne}/presentation/image-640"]|
             )

      assert has_element?(live, ~s|#listening-cover[alt="Cover"]|)
      assert has_element?(live, "#listening-cover-from", "From the file")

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

    test "§8.5 every role a credit may be in is said in words" do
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

    test "§5.3 what the tags state none of is said as unknown on the line",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(
               live,
               "#listening-said #listening-issuer-absent",
               "Publisher: unknown"
             )

      assert has_element?(
               live,
               "#listening-said #listening-issued-absent",
               "Date: unknown"
             )

      assert has_element?(live, "#listening-issuer-absent svg")
      refute has_element?(live, "#listening-credits-absent")
    end

    test "§5.2 a date a person looked for and did not find is said so on the line",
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

      assert has_element?(live, "#listening-issued-absent", "Date: sought, not found")
      refute has_element?(live, "#listening-issued-absent", "unknown")
    end

    test "Not right? opens each value the line shows, as the tags state it",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")

      assert has_element?(live, "#listening-not-right:not([aria-label])", "Correct")

      live |> element("#listening-not-right") |> render_click()

      assert has_element?(live, ~s|#listening-correct-name[value="A Wizard of Earthsea"]|)

      assert has_element?(
               live,
               ~s|#listening-correct-author button[aria-label="Remove “#{isolated("Ursula K. Le Guin")}”"]|
             )

      assert has_element?(
               live,
               ~s|#listening-correct-narrator button[aria-label="Remove “#{isolated("Rob Inglis")}”"]|
             )

      assert has_element?(live, "#listening-correct-author-from", "From the file's tags")
      assert has_element?(live, "#listening-correct-issuer-from", "None in the file's tags")
      assert has_element?(live, "#listening-correct-issued-from", "None in the file's tags")
      refute has_element?(live, "#listening-not-right")
    end

    test "someone taken off and someone new added is recorded, said and acknowledged",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()

      live
      |> element(
        ~s|#listening-correct-author button[aria-label="Remove “#{isolated("Ursula K. Le Guin")}”"]|
      )
      |> render_click()

      live
      |> form("#listening-correcting", %{"find" => %{"author" => "Ursula Le Guin"}})
      |> render_change(%{"_target" => ["find", "author"]})

      assert has_element?(
               live,
               "#listening-correct-author-from",
               "Not yet recorded · #{isolated("Ursula K. Le Guin")} removed · 1 in the file's tags"
             )

      assert has_element?(
               live,
               "#listening-found-author",
               "No one named “#{isolated("Ursula Le Guin")}”"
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
               "Corrected on #{corrected_today()}: author · others from the file's tags"
             )

      assert has_element?(live, "#listening-recorded", "Recorded: author · file's tags unchanged")
    end

    test "A.2.7 §17.7 someone already known is offered with how much they are credited on",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()

      live
      |> form("#listening-correcting", %{"find" => %{"narrator" => "inglis"}})
      |> render_change(%{"_target" => ["find", "narrator"]})

      assert has_element?(live, "#listening-offers-narrator button[data-offer]", "Rob Inglis")

      assert has_element?(
               live,
               "#listening-offers-narrator button[data-offer]",
               "Credited on 1 holding"
             )

      refute has_element?(live, "#listening-correcting [role=option]")
      refute has_element?(live, "#listening-correcting [role=listbox]")

      found = "1 person"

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
      assert has_element?(live, "#listening-recorded", "Put back from the tags: date")
      assert has_element?(live, "#listening-stated", "From the file's tags")
    end

    test "a date in no form a date takes is refused beside it, and nothing is recorded",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()
      live |> form("#listening-correcting", %{"issued" => "November 1968"}) |> render_submit()

      assert has_element?(
               live,
               "#listening-correct-issued-refused",
               "Not a date · 1987, 1987-06 or 1987-06-14"
             )

      assert has_element?(live, ~s|#listening-correct-issued[aria-invalid="true"]|)

      assert has_element?(
               live,
               ~s|#listening-correct-issued[aria-describedby~="listening-correct-issued-refused"]|
             )

      assert has_element?(
               live,
               "#shell-announcement",
               "Not recorded · Not a date"
             )

      refute has_element?(live, "#listening-recorded")
    end

    test "recording what it already says records nothing, and says so",
         %{conn: conn, book: book} do
      {:ok, live, _html} = live(conn, ~p"/works/#{book}/play")
      live |> element("#listening-not-right") |> render_click()
      live |> form("#listening-correcting") |> render_submit()

      assert has_element?(live, "#listening-recorded", "No changes")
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
      assert has_element?(live, "#release-tracks", "1 disc")
    end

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

    test "§5.3 what its bytes are held as is said, and a match nobody has made is said as that",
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

      assert has_element?(live, "#release-stated", "From the files' tags")

      assert has_element?(live, "#release-facts", "Ripped from")
      assert has_element?(live, "#release-facts", "CD")
    end

    test "the year it was issued is said, as its songs and its tile say it",
         %{conn: conn, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(live, "#release-said", "1959")
      refute has_element?(live, "#release-said", ~r/1959-\d/)
    end

    test "§16.3 bytes nobody has checked are unverified, and checked ones say when",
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

    test "§12.3 Queue puts its tracks in the queue without playing them",
         %{conn: conn, library: library, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      live |> element("#release-queue") |> render_click()

      [queue] = Pluteus.Consumption.PlayQueue |> Repo.all() |> Repo.preload(:entries)

      assert queue.current_index == nil

      assert queue.entries |> Enum.sort_by(& &1.position) |> Enum.map(& &1.res_id) ==
               [library.songs["01 So What.flac"], library.songs["02 Freddie.flac"]]
    end

    test "§15.1 a name that is not right is replaced by the household's own, where it is shown",
         %{conn: conn, release: release} do
      {:ok, live, _html} = live(conn, ~p"/works/#{release}/play")

      corrected(live, %{"name" => "Kind of Blue (Legacy Edition)"})

      assert has_element?(live, "#release-name", "Kind of Blue (Legacy Edition)")

      assert has_element?(live, "#release-recorded", "Recorded: name · files' tags unchanged")

      assert has_element?(live, "#release-stated", "Corrected on ")

      {:ok, again, _html} = live(conn, ~p"/works/#{release}/play")

      assert has_element?(again, "#release-name", "Kind of Blue (Legacy Edition)")
    end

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
      assert has_element?(live, "#release-stated", "Corrected on ")

      live |> element("#release-not-right") |> render_click()
      live |> element("#release-put-back-issued") |> render_click()

      assert has_element?(live, "#release-said", "1959")
      assert has_element?(live, "#release-recorded", "Put back from the tags: date")
    end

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
               "No label named “#{isolated("Blue Note")}”"
             )

      live |> element("#release-offer-issuer-new-blue-note") |> render_click()
      live |> form("#release-correcting") |> render_submit()

      assert has_element?(live, "#release-said", isolated("Blue Note"))
      assert has_element?(live, "#release-recorded", "Recorded: label")
    end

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
      assert has_element?(live, "#release-correct-issued-from", "Files' tags: ")
    end
  end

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
      assert has_element?(live, ~s|label[for="page-at"]|, "Position")
    end

    test "turning the page moves the position", %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 3)

      {:ok, live, _html} = live(conn, ~p"/works/#{comic}/read")

      live |> element(~s|#page-position button[phx-value-to="1"]|) |> render_click()

      assert has_element?(live, "#page-position", "Page 2 of 3")
    end

    test "a page outside the issue is clamped to it", %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 3)

      {:ok, live, _html} = live(conn, ~p"/works/#{comic}/read")

      live |> element("#page-at") |> render_change(%{"to" => "40"})

      assert has_element?(live, "#page-position", "Page 3 of 3")
    end

    test "a holding whose pages nothing counted has no page to turn to", %{conn: conn} do
      issue = named("An issue", "comic_issue")

      {:ok, live, html} = live(conn, ~p"/works/#{issue}/read")

      assert html =~ ~s|id="page-absence"|
      assert has_element?(live, "#page-absence", "Pages not counted")
      refute html =~ ~s|id="page-position"|
    end
  end

  describe "§11.2, §11.6. A page absent is a state, inside the box kept for it" do
    test "a page nothing has made yet says so, and the box is the category's ratio",
         %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 2)

      {:ok, live, html} = live(conn, ~p"/works/#{comic}/read")

      assert html =~ ~s|id="page-absent"|
      assert has_element?(live, "#page-absent", "Not made yet")
      assert html =~ "aspect-ratio: 0.6471"
      assert html =~ "Page 1 of 2"
    end

    test "a page that has been made is shown at its own shape, at every width held",
         %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 2)
      subject = manifestation_of(comic)

      {:ok, made} = Generate.run(subject, "image-160", 0)
      on_exit(fn -> Storage.delete(made.location) end)

      {:ok, _live, html} = live(conn, ~p"/works/#{comic}/read")

      assert html =~ ~s|id="page-image"|
      assert html =~ ~s|alt="Page 1"|
      assert html =~ "presentation/image-160/0 #{made.width}w"
      assert html =~ "aspect-ratio: #{Geometry.ratio(made.width, made.height)}"
      refute html =~ "aspect-ratio: 0.6471"
    end

    test "a page made while the surface is open is drawn when it arrives",
         %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 2)

      {:ok, live, _html} = live(conn, ~p"/works/#{comic}/read")

      assert has_element?(live, "#page-absent", "Not made yet")

      {:ok, made} = Generate.run(manifestation_of(comic), "image-160", 0)
      on_exit(fn -> Storage.delete(made.location) end)

      send(live.pid, :page_again)

      assert render(live) =~ ~s|id="page-image"|
    end

    test "a width nothing has made is not offered", %{conn: conn, inbox: inbox} do
      comic = a_comic(inbox, 2)

      {:ok, made} = Generate.run(manifestation_of(comic), "image-160", 0)
      on_exit(fn -> Storage.delete(made.location) end)

      {:ok, _live, html} = live(conn, ~p"/works/#{comic}/read")

      refute html =~ "presentation/image-2048/0"
    end

    test "§5.2 a page a tool could not read says so, and is not asked for again",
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

      assert has_element?(live, "#page-absent-title", "Preview not made")
      assert has_element?(live, "#page-absent-why", "Image tool error")
      assert has_element?(live, "#page-absent-facts dt", "Exit status")

      assert has_element?(
               live,
               ~s|a#page-absent-remedy[href="/findings#group-normalize-derivative_not_generated"]|,
               "Make again"
             )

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

    test "A.3.4 the measure is 55 ch, with the characters it holds in the face",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")

      assert has_element?(live, ~s|#preference-reading_measure[value="55"]|)

      said = "About 62 characters"
      assert has_element?(live, ~s|#preference-reading_measure[aria-valuetext="#{said}"]|)
      assert has_element?(live, "#preference-reading_measure-said", said)
      refute has_element?(live, "#preference-reading_measure-said", "55 ch")

      live |> element("#preference-reading_face-sans") |> render_click()

      assert has_element?(live, "#preference-reading_measure-said", "About 71 characters")
    end

    test "a spacing of nothing is said as none, and any other in em",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")

      assert has_element?(live, ~s|#preference-reading_letter_spacing[aria-valuetext="None"]|)
      assert has_element?(live, "#preference-reading_letter_spacing-said", "None")

      live |> element("#preference-reading_letter_spacing-more") |> render_click()

      assert has_element?(live, "#preference-reading_letter_spacing-said", "0.01 em")
    end

    test "A.3.6 the theme's third choice is the interface's own, and is named for it",
         %{conn: conn, inbox: inbox} do
      book = a_book(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{book}/read")

      assert has_element?(
               live,
               ~s|#preference-reading_theme-interface[aria-pressed="true"]|,
               "Interface"
             )

      refute has_element?(live, "#reading-preferences", "Follow")
      refute has_element?(live, "#reader-text[data-reading-theme]")
    end

    test "§17.5 each quantity steps either way by the registry's step, to its bounds",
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
    test "a player starts the rail collapsed and carries both of its toggles",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, live, _html} = live(conn, ~p"/works/#{film}/play")

      assert has_element?(live, "#shell[data-rail-narrow]")

      assert has_element?(
               live,
               ~s|#rail-expand[data-rail-toggle="collapsed"][aria-expanded="false"]|
             )

      assert has_element?(
               live,
               ~s|#rail-collapse[data-rail-toggle="expanded"][aria-expanded="true"]|
             )
    end

    test "a surface holding its own medium carries no queue player",
         %{conn: conn, inbox: inbox} do
      film = a_film(inbox)

      {:ok, _live, html} = live(conn, ~p"/works/#{film}/play")

      refute html =~ ~s|id="transport-live"|
    end

    test "a surface that starts the queue carries the player that outlives it",
         %{conn: conn} do
      song = named("A song", "music_recording")

      {:ok, _live, html} = live(conn, ~p"/works/#{song}/play")

      assert html =~ ~s|id="transport-live"|
    end
  end

  defp a_film(inbox, opts \\ []) do
    drop!(inbox, "home video/#{unique_prefix()}/duck.mkv", media!(:film, opts))

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    Place.place_due(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  defp a_photograph(inbox) do
    drop!(inbox, "photos/#{unique_prefix()}/IMG_0001.png", media!(:png))

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  defp a_scan(inbox) do
    drop!(inbox, "#{unique_prefix()}/scans/letters/letter.png", words_on_paper())

    [id] = inbox |> acquire_settled!(@t0) |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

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

  defp a_reading(inbox, opts) do
    drop!(
      inbox,
      "#{unique_prefix()}/earthsea.m4b",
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

  defp drawing(name) do
    rendered = render_component(&PluteusWeb.Icon.icon/1, name: name)
    [_whole, path] = Regex.run(~r/ d="([^"]+)"/, rendered)

    path
  end
end
