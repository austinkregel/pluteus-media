defmodule PluteusWeb.EntityLiveTest do
  @moduledoc "An entity's page as a person reaches it: works, agents, series and kinds."

  use PluteusWeb.ConnCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Ecto.Query, only: [from: 2, subquery: 1]
  import Pluteus.ConsumptionFixtures
  import Pluteus.IngestFixtures
  import Pluteus.SeriesFixtures

  alias Pluteus.Annotations
  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Res
  alias Pluteus.Events
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.SerialKey
  alias Pluteus.Lifecycle
  alias Pluteus.MusicFixtures
  alias Pluteus.Presentation
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Workers.GeneratePresentationAsset
  alias PluteusWeb.Native

  setup %{conn: conn} do
    library = MusicFixtures.library!()

    %{
      conn: conn |> signed_in_as(a_subject()) |> on_a_surface(),
      library: library,
      inbox: inbox!(),
      album: work_of(library.albums["01 So What.flac"])
    }
  end

  describe "§9.1. The kind a page answers for is fixed by its address" do
    test "the session a surface mounts from carries nothing belonging to one address",
         %{conn: conn, album: album} do
      rendered = as_a_person(conn, ~p"/works/#{album}")
      session = PluteusWeb.Interface.session(rendered)

      assert Map.keys(session) |> Enum.sort() ==
               ~w(assigner_id contexts device_id device_revoked language principal_id)

      refute Map.has_key?(session, "kind")
    end

    test "every path the registry names answers with its own kind" do
      for {kind, path} <- Native.paths() do
        assert Native.kind_at([path, "an-identifier"]) == kind
      end
    end

    test "a path the registry does not name answers with no kind" do
      assert Native.kind_at(["nothing-is-served-here", "an-identifier"]) == nil
      assert Native.kind_at(["works"]) == nil
      assert Native.kind_at([]) == nil
    end

    test "a kind is never rebuilt from a string the request carried" do
      source = File.read!("lib/pluteus_web/live/entity_live.ex")

      refute source =~ "to_existing_atom",
             "the page builds an atom from a string; read the kind from the registry"
    end
  end

  describe "§9.1, §10.1. A work answers with the interface where one is asked for" do
    test "an album renders, named and said to be what it is", %{conn: conn, album: album} do
      rendered = as_a_person(conn, ~p"/works/#{album}")

      assert rendered.status == 200
      assert html_response(rendered, 200) =~ "Kind of Blue"
    end

    test "the same address answers the representation where none is asked for",
         %{conn: conn, album: album} do
      answered = get(conn, ~p"/works/#{album}")

      assert json_response(answered, 200)["kind"] == "work"
    end
  end

  describe "§8.4 band 2. The primary action is said by what the holding is" do
    test "a release's page offers Play, leading to its player", %{conn: conn, album: album} do
      {:ok, live, _html} = live(interface(conn), ~p"/works/#{album}")

      assert has_element?(live, ~s|#entity-primary-action[href="/works/#{album}/play"]|, "Play")
    end

    test "a film's page offers Play", %{conn: conn} do
      film = a_work_of("Elevator to the Gallows", "film")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{film}")

      assert has_element?(live, ~s|#entity-primary-action[href="/works/#{film}/play"]|, "Play")
    end

    test "a document's page offers Read, leading to its reader", %{conn: conn} do
      document = a_work_of("Letters home", "document")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{document}")

      assert has_element?(
               live,
               ~s|#entity-primary-action[href="/works/#{document}/read"]|,
               "Read"
             )

      refute has_element?(live, "#entity-primary-action", "Play")
    end
  end

  describe "§8.4. Every res the page relates to is linked at the address it has" do
    test "an album links to the artist it credits", %{conn: conn, album: album} do
      body = conn |> as_a_person(~p"/works/#{album}") |> html_response(200)

      assert body =~ "/artists/"
    end

    test "its credits are said by role and name, each linked, and not as the record's fields",
         %{conn: conn, album: album} do
      {:ok, live, html} = live(interface(conn), ~p"/works/#{album}")

      assert has_element?(live, ~s|span.block a[id^="credit-"][href^="/artists/"]|)
      assert has_element?(live, "span.block", ~r/^\s*By\s/)
      refute html =~ "agent_id: "
      refute html =~ "musicbrainz_id: "
    end

    test "it links to what realizes it", %{conn: conn, album: album} do
      body = conn |> as_a_person(~p"/works/#{album}") |> html_response(200)

      assert body =~ "/expressions/"
    end
  end

  describe "§8.4. An agent's page is what it is credited on" do
    test "its releases are the holdings, and not their tracks",
         %{conn: conn, album: album, library: library} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      assert has_element?(live, "#agent-name", library.artist)
      assert has_element?(live, "#agent-name-from", "From the files")

      assert has_element?(live, ~s|#agent-releases a[href="/works/#{album}/play"]|)

      assert has_element?(live, "#agent-facts", "Releases")
      assert live |> element("#agent-releases") |> render() =~ ~r|>\s*Oldest first\s*<|
      assert match?([_one, _two | _more], tracks(library))
    end

    test "a release that holds a cover is drawn with it", %{conn: conn, album: album} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")
      picture = "#agent-holding-picture-#{album}"

      assert has_element?(live, ~s|#{picture}-absent[data-state="not_yet_examined"]|)
      refute has_element?(live, "img#{picture}")

      assert [%{args: %{"subject_id" => cover, "profile" => "image-320"} = args}] =
               all_enqueued(worker: GeneratePresentationAsset)

      :ok = perform_job(GeneratePresentationAsset, args)
      made = Presentation.get(cover, "image-320")
      on_exit(fn -> Storage.delete(made.location) end)

      assert has_element?(
               live,
               ~s|img#{picture}[src="/manifestations/#{cover}/presentation/image-320"]|
             )

      refute has_element?(live, "#{picture}-absent")
    end

    test "§16.2 what nobody has checked is said on the release and in the facts",
         %{conn: conn, album: album} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      assert has_element?(live, "#agent-holding-#{album}", "Unverified")
      assert has_element?(live, "#agent-integrity", "1 unverified")
      assert has_element?(live, "#agent-integrity-of", "Kind of Blue")
    end

    test "Play fills the queue with everything of theirs that plays and starts it",
         %{conn: conn, album: album, library: library} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      live |> element("#agent-play") |> render_click()
      played(live)

      [queue] = Pluteus.Consumption.PlayQueue |> Repo.all() |> Repo.preload(:entries)

      assert queue.current_index == 0

      assert queue.entries |> Enum.sort_by(& &1.position) |> Enum.map(& &1.res_id) ==
               [library.songs["01 So What.flac"], library.songs["02 Freddie.flac"]]

      assert has_element?(live, "#agent-holding-#{album}", "Playing")
    end

    test "Play leaves out a film of theirs, which the bar has no picture to show",
         %{conn: conn, album: album, library: library} do
      artist = credited_on(conn, album)
      film = a_film_by(artist, "Elevator to the Gallows")

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      assert has_element?(live, "#agent-holding-#{film}", "Elevator to the Gallows")

      live |> element("#agent-play") |> render_click()
      played(live)

      [queue] = Pluteus.Consumption.PlayQueue |> Repo.all() |> Repo.preload(:entries)

      assert queue.entries |> Enum.sort_by(& &1.position) |> Enum.map(& &1.res_id) ==
               [library.songs["01 So What.flac"], library.songs["02 Freddie.flac"]]
    end

    test "Somebody credited with nothing but films is offered neither Play nor Shuffle",
         %{conn: conn} do
      {:ok, %{res: director}} =
        Catalog.create_named_res(:artist, %{nomen_string: "Louis Malle", provenance: :automatic})

      film = a_film_by(director.id, "Elevator to the Gallows")

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{director.id}")

      assert has_element?(live, "#agent-holding-#{film}", "Elevator to the Gallows")
      refute has_element?(live, "#agent-play")
      refute has_element?(live, "#agent-shuffle")
    end

    test "Shuffle fills the queue with the same entries, each still from its release",
         %{conn: conn, album: album, library: library} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      live |> element("#agent-shuffle") |> render_click()
      played(live)

      [queue] = Pluteus.Consumption.PlayQueue |> Repo.all() |> Repo.preload(:entries)

      assert queue.current_index == 0

      assert queue.entries |> Enum.map(& &1.res_id) |> Enum.sort() ==
               Enum.sort([library.songs["01 So What.flac"], library.songs["02 Freddie.flac"]])

      assert Enum.all?(queue.entries, &(&1.queued_from == album))
    end

    test "the releases are ordered oldest first, and the other way on asking",
         %{conn: conn, album: album} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      live |> element("#agent-releases-order") |> render_click()

      assert live |> element("#agent-releases") |> render() =~ ~r|>\s*Newest first\s*<|
      assert has_element?(live, "#agent-releases-order", "Oldest first")
    end

    test "§15.1 a name that is not right is replaced by the household's own",
         %{conn: conn, album: album, library: library} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      assert has_element?(live, "#agent-not-right:not([aria-label])", "Rename")

      live |> element("#agent-not-right") |> render_click()
      live |> form("#agent-naming", %{"name" => "The Miles Davis Sextet"}) |> render_submit()

      assert has_element?(live, "#agent-name", "The Miles Davis Sextet")
      assert has_element?(live, "#agent-named", "Named #{isolated("The Miles Davis Sextet")}.")
      assert has_element?(live, "#agent-name-from", "Named by the household")
      assert has_element?(live, "#agent-also", library.artist)
    end

    test "§8.4 band 7 what someone writes about them is kept on the page",
         %{conn: conn, album: album} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      assert has_element?(live, "#agent-notes-heading", "History")
      assert has_element?(live, "#agent-notes", "None")
      assert has_element?(live, "#agent-write:not([aria-label])", "Write")

      live |> element("#agent-write") |> render_click()

      live
      |> form("#agent-writing", %{
        "text" => "Recorded in two sessions at Columbia's 30th Street Studio."
      })
      |> render_submit()

      assert has_element?(live, "#agent-notes article", "30th Street Studio")

      assert has_element?(
               live,
               "#agent-notes article",
               Calendar.strftime(Date.utc_today(), "%-d %B %Y")
             )

      refute has_element?(live, "#agent-notes", "None")
    end

    test "§8.4 band 6 the holdings beside theirs are offered by year and by arrival, counting the others",
         %{conn: conn, album: album} do
      artist = credited_on(conn, album)
      same_year = Catalog.create_work(%{nomen_string: "Giant Steps", provenance: :automatic})
      {:ok, %{work: beside, manifestation: manifestation}} = same_year
      issued(manifestation.id, "1959-03")

      day = arrival_day(album)
      others = arrived_on(day) - 1

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      assert has_element?(live, "#agent-connection-year", "Released in")
      assert has_element?(live, "#agent-connection-year", "1959")
      assert has_element?(live, "#agent-connection-year", "· 1 other")
      assert has_element?(live, ~s|#agent-connection-year[href="/everything?year=1959"]|)

      assert has_element?(live, "#agent-connection-arrived", "Arrived on")
      assert has_element?(live, "#agent-connection-arrived", "· #{others} other")

      assert has_element?(
               live,
               ~s|#agent-connection-arrived[href="/recently-added?arrived=#{day}"]|
             )

      assert beside.id in ids_in(%{"year" => "1959"})
    end

    test "a connection leading to nothing but their own is not offered",
         %{conn: conn, album: album} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      refute has_element?(live, "#agent-connection-year")
    end

    test "an artist nothing has narrowed carries no groups door", %{conn: conn, album: album} do
      artist = credited_on(conn, album)

      {:ok, live, _html} = live(interface(conn), ~p"/artists/#{artist}")

      refute has_element?(live, "#agent-connection-groups")
    end

    test "a holding is not an agent, and carries no agent's page", %{conn: conn, album: album} do
      body = conn |> as_a_person(~p"/works/#{album}") |> html_response(200)

      refute body =~ ~s|id="agent"|
    end
  end

  describe "§8.4. A work that gathers others lists what it gathers" do
    test "a series lists its episodes in the order its manifestation arranges them",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      body = conn |> as_a_person(~p"/works/#{series}") |> html_response(200)

      assert body =~ ~s|id="entity-members"|
      assert body =~ "Episodes"
      assert body =~ "2 episodes, all held"
      refute body =~ "in arrangement order"
      assert body =~ "101 - Pilot"
      assert body =~ "102 - Square Peg"
    end

    test "§5.2 an episode the catalog records and the household does not hold is drawn as not held",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv"])
      absent = recorded_not_held(series, 102, "Square Peg")

      body = conn |> as_a_person(~p"/works/#{series}") |> html_response(200)

      assert body =~ "1 of 2 episodes held"
      assert body =~ ~s|id="member-#{absent}"|
      assert body =~ "Not held"
      assert body =~ "Square Peg"
    end

    test "§8.4 band 1 a series says it is a series and how many of its episodes are held",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv"])
      _absent = recorded_not_held(series, 1002, "Square Peg")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, "#entity-kind", "Series")
      assert has_element?(live, ~s|#entity-kind[href="/everything?category=television_series"]|)
      assert has_element?(live, "#entity-said", "1 of 2 episodes held")
      assert has_element?(live, "#entity-kind svg")
    end

    test "§8.3 a series numbered within seasons is listed one season at a time, each episode by its number",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv"])
      first = recorded_not_held(series, 1001, "Pilot")
      second = recorded_not_held(series, 2003, "Homecoming")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, ~s|#entity-season-none-choice[aria-pressed="true"]|, "No season")
      assert has_element?(live, "#entity-season-1-choice", "Season 1")
      assert has_element?(live, "#entity-season-2-choice", "Season 2")
      assert has_element?(live, "#entity-season-none", "No season")
      assert has_element?(live, ~s|[aria-labelledby="entity-season-none"]|, "101 - Pilot")
      refute has_element?(live, "#member-#{first}")

      live |> element("#entity-season-1-choice") |> render_click()

      assert has_element?(live, ~s|#entity-season-1-choice[aria-pressed="true"]|)
      assert has_element?(live, ~s|[aria-labelledby="entity-season-1"] #member-#{first}|)
      refute has_element?(live, "#entity-season-none")

      live |> element("#entity-season-2-choice") |> render_click()

      assert has_element?(live, ~s|[aria-labelledby="entity-season-2"] #member-#{second}|, "3")
      refute has_element?(live, "#entity-members", "2003")
    end

    test "spec-01 §14.3 an episode in the recycle bin is not listed, nor a season left with none",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv"])
      gone = for n <- 1..2, do: recorded_not_held(series, 1000 + n, "Episode #{n}")
      first = recorded_not_held(series, 2001, "Homecoming")
      second = recorded_not_held(series, 2002, "Square Peg")
      {:ok, member} = Principals.create_principal(%{role: "member"})

      recyclings =
        for episode <- [second | gone] do
          {:ok, recycling} = Lifecycle.recycle(work_of(episode), member.id)
          recycling.id
        end

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, "#entity-said", "1 of 2 episodes held")
      refute has_element?(live, "#entity-season-1-choice")
      live |> element("#entity-season-2-choice") |> render_click()
      assert has_element?(live, "#member-#{first}")
      refute has_element?(live, "#member-#{second}")

      for recycling <- recyclings, do: {:ok, _} = Lifecycle.restore(recycling)
      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, "#entity-said", "1 of 5 episodes held")
      assert has_element?(live, "#entity-season-1-choice", "Season 1")
    end

    test "a season the page does not list cannot be chosen", %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv"])
      _first = recorded_not_held(series, 1001, "Pilot")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      Process.flag(:trap_exit, true)

      assert {{%ArgumentError{message: message}, _stack}, _call} =
               catch_exit(render_click(live, "season", %{"season" => "9"}))

      assert message =~ "is not a season this page lists"
    end

    test "a season says how many it lists and how long the held ones last",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv"])
      _absent = recorded_not_held(series, 102, "Square Peg")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, "#entity-members-said", "2 episodes")
    end

    test "A.8.8 a run of episodes not held is one row saying how many, with the not-held marker",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv"])
      [first | _rest] = for n <- 2..5, do: recorded_not_held(series, 1000 + n, "Episode #{n}")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")
      live |> element("#entity-season-1-choice") |> render_click()

      assert has_element?(live, "#member-run-#{first}", "4 episodes not held")
      assert has_element?(live, "#member-run-#{first}", "2–5")
      assert has_element?(live, "#member-run-#{first} svg")
      refute has_element?(live, "#entity-members", "Episode 3")
    end

    test "§6.3 an episode with no name this profile may see carries its composed name",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv"])
      {:ok, someone_else} = Catalog.create_res(%{kind: :person})

      {:ok, %{manifestation: episode}} =
        Catalog.create_work(%{
          nomen_string: "Dad's favourite",
          provenance: :local,
          assigner_id: someone_else.id,
          assigner_kind: :person
        })

      {:ok, _part} = Catalog.add_manifestation_part(gathering(series), episode.id, 1002)

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")
      live |> element("#entity-season-1-choice") |> render_click()

      assert has_element?(live, "#member-#{episode.id}", "Holding")
      refute has_element?(live, "#member-#{episode.id}", "Dad's favourite")
    end

    test "§8.1 a series' action reaches a member rather than being disabled",
         %{conn: conn, inbox: inbox} do
      series = a_series(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, "#entity-primary-action", "Play #{isolated("101 - Pilot")}")
      refute has_element?(live, "#entity-primary-action[disabled]")
      refute has_element?(live, "#entity-action-why")
    end

    test "spec-04 §6.5 a film lists its extras, and an extra leads back to its film",
         %{conn: conn, inbox: inbox} do
      placed =
        ingest!(inbox, %{
          "movies/Cars/Cars.mkv" => media!(:film),
          "movies/Cars/Featurettes/Graphics.mkv" => media!(:film, duration: 2)
        })

      film = placed |> Enum.find(&(&1.category == "film")) |> manifestation_of()
      extra = placed |> Enum.find(&(&1.category == "extra")) |> manifestation_of()

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{work_of(film)}")
      assert has_element?(live, "#entity-extras-heading", "Extras")
      assert has_element?(live, "#entity-extras-said", ~r/^\s*1( ·|\s*$)/)
      assert has_element?(live, "#entity-extras #member-#{extra}", "Graphics")
      refute has_element?(live, "#entity-extra-of")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{work_of(extra)}")
      assert has_element?(live, "#entity-kind", "Extras")

      assert has_element?(
               live,
               ~s|#entity-extra-of[href="/works/#{work_of(film)}"]|,
               ~r/Extra of\s+Cars/
             )

      refute has_element?(live, "#entity-extras")
    end

    test "a holding that gathers nothing carries no such band", %{conn: conn, library: library} do
      track = work_of(library.songs["01 So What.flac"])

      body = conn |> as_a_person(~p"/works/#{track}") |> html_response(200)

      refute body =~ ~s|id="entity-members"|
    end

    test "a release carries no such band, because what it arranges is not its tracks",
         %{conn: conn, album: album} do
      body = conn |> as_a_person(~p"/works/#{album}") |> html_response(200)

      refute body =~ ~s|id="entity-members"|
    end
  end

  describe "§8.1 A series' action carries on from where the person is" do
    setup %{conn: conn} do
      subject = a_subject()
      conn = conn |> signed_in_as(subject) |> on_a_surface()

      %{conn: conn, principal: Principals.principal_for(issuer(), subject)}
    end

    test "an episode left part way through is resumed, by its place and how far in",
         %{conn: conn, principal: principal, inbox: inbox} do
      %{series: series, episodes: [_first, second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      television = PrincipalFixtures.a_device(principal.id, "Living room television")
      position!(principal.id, second.res, television.id, 600_000, playing: false)

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, "#entity-primary-action", "Resume season 1, episode 2")
      assert has_element?(live, "#entity-reached", "10:00")
      assert has_element?(live, "#member-reached-#{second.res}")
    end

    test "after the last episode watched, the next one is played, and the series counts what is watched",
         %{conn: conn, principal: principal, inbox: inbox} do
      %{series: series, episodes: [first, _second]} =
        series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      {:ok, _event} = Events.record(principal.id, first.res, "played")

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, "#entity-primary-action", "Play season 1, episode 2")
      refute has_element?(live, "#entity-reached")
      assert has_element?(live, "#entity-watched", "1 of 2 watched")
      assert has_element?(live, "#member-#{first.res}", "Watched")
      assert has_element?(live, "#entity-said", "1 season")
      assert has_element?(live, "#entity-said", "2 episodes, all held")
    end

    test "with nothing watched, the series carries no watched count",
         %{conn: conn, inbox: inbox} do
      %{series: series} = series!(inbox, ["101 - Pilot.mkv", "102 - Square Peg.mkv"])

      {:ok, live, _html} = live(interface(conn), ~p"/works/#{series}")

      assert has_element?(live, "#entity-primary-action", "Play season 1, episode 1")
      refute has_element?(live, "#entity-watched")
      refute has_element?(live, "#entity-seasons")
    end
  end

  describe "§10.1. Every res the model admits has an address" do
    test "every kind that names a subtype is served under a path" do
      for kind <- Res.kinds() -- Native.addressless() do
        assert Map.has_key?(Native.paths(), kind),
               "a res of kind #{kind} can be held and cannot be addressed"
      end
    end

    test "the kinds §9.1 says answer with an interface are the ones that do" do
      for kind <- ~w(person collective_agent artist)a do
        assert Native.negotiates?(kind), "#{kind} is an agent and answers no interface"
      end

      for kind <- ~w(nomen annotation asset)a do
        refute Native.negotiates?(kind), "#{kind} answers an interface §9.1 denies it"
      end
    end
  end

  describe "§9.1. A kind with no interface page stays reachable as the representation" do
    test "an asset answers JSON whatever was asked for", %{conn: conn, library: library} do
      [asset] = Catalog.assets_of(item_of(library.songs["01 So What.flac"]))

      answered = as_a_person(conn, ~p"/assets/#{asset.id}")

      assert json_response(answered, 200)["kind"] == "asset"
    end
  end

  describe "§8.4. A tool's measurements are one counted note" do
    test "the vector is counted beside its tool and version, and no measure is named",
         %{conn: conn} do
      {:ok, %{manifestation: manifestation}} = Catalog.create_work("The Dig")

      {:ok, derivation} =
        Annotations.record_derivation(%{
          tool: "pluteus-native",
          version: "2",
          input_id: manifestation.id,
          parameters: %{},
          derived_at: DateTime.utc_now()
        })

      {:ok, _measured} =
        Annotations.annotate(%{
          target_id: manifestation.id,
          body_type: "measurements",
          body: %{"mfcc_02" => -12.3, "chroma_c_sharp" => 0.08, "loudness_lufs" => -14.2},
          derivation_id: derivation.id
        })

      body = conn |> as_a_person(~p"/manifestations/#{manifestation.id}") |> html_response(200)

      assert body =~ "3 values"
      assert body =~ "Measurements · pluteus-native 2"
      assert body =~ "-14.2 LUFS"
      refute body =~ "mfcc"
      refute body =~ "Mfcc"
      refute body =~ "Chroma"
    end
  end

  defp a_series(inbox, file_names) do
    prefix = unique_prefix()

    files =
      for name <- file_names,
          into: %{},
          do: {"#{prefix}/TV/Pinwheel/Season 01/#{name}", media!(:film)}

    [episode | _rest] = ingest!(inbox, files)
    work = work_of(manifestation_of(episode))

    case Catalog.inspirations_of(work) do
      [%{inspiration_id: series}] ->
        series

      joined ->
        findings =
          Repo.all(
            from f in Finding,
              where: f.acquisition_id == ^episode.id,
              select: {f.stage, f.kind, f.detail}
          )

        keys = Repo.all(from k in SerialKey, select: {k.key, k.serial_work_id})

        flunk("""
        the episode joined #{inspect(joined)} rather than one series
          category: #{inspect(Catalog.category_of(work, Place.category_scheme()))}
          acquisition: #{inspect(Map.take(episode, [:state, :category, :media_class, :inbox_path]))}
          findings: #{inspect(findings)}
          serial keys: #{inspect(keys)}
        """)
    end
  end

  defp recorded_not_held(series, position, name) do
    {:ok, %{manifestation: manifestation}} =
      Catalog.create_work(%{nomen_string: name, provenance: :automatic})

    {:ok, _part} =
      Catalog.add_manifestation_part(gathering(series), manifestation.id, position)

    manifestation.id
  end

  defp gathering(work_id) do
    [expression | _rest] = Catalog.expressions_of(work_id)
    [manifestation | _more] = Catalog.manifestations_of(expression.id)

    manifestation.id
  end

  defp manifestation_of(acquisition) do
    Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
  end

  defp ingest!(inbox, files) do
    for {path, bytes} <- files, do: drop!(inbox, path, bytes)

    report = acquire_settled!(inbox)
    ids = acquired(report)

    unless length(ids) == map_size(files) do
      flunk("#{map_size(files)} dropped, #{length(ids)} acquired: #{inspect(report.files)}")
    end

    place_all!(inbox)
    Normalize.normalize_due()

    ids |> Enum.map(&Ingest.get_acquisition!/1) |> Enum.sort_by(& &1.inbox_path)
  end

  defp as_a_person(conn, path) do
    conn |> interface() |> get(path)
  end

  defp interface(conn), do: Plug.Conn.put_req_header(conn, "accept", "text/html")

  defp played(live), do: live |> find_live_child("transport-live") |> render()

  defp work_of(manifestation_id) do
    [expression | _rest] = Catalog.content_expressions_in(manifestation_id)

    expression.work_id
  end

  defp credited_on(conn, work_id) do
    body = conn |> as_a_person(~p"/works/#{work_id}") |> html_response(200)

    [_whole, artist] = Regex.run(~r|/artists/([0-9a-f-]{36})|, body)

    artist
  end

  defp a_film_by(artist, name) do
    {:ok, %{work: film}} = Catalog.create_work(%{nomen_string: name, provenance: :automatic})
    {:ok, _} = Catalog.categorize(film.id, Place.category_scheme(), "film", :automatic)

    %Credit{}
    |> Credit.changeset(%{
      work_id: film.id,
      role: :artist,
      position: 1,
      name: "As credited",
      agent_id: artist,
      agent_kind: :artist,
      provenance: :automatic
    })
    |> Repo.insert!()

    film.id
  end

  defp a_work_of(name, category) do
    {:ok, %{work: work}} = Catalog.create_work(%{nomen_string: name, provenance: :automatic})
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)

    work.id
  end

  defp tracks(library), do: for({_name, held} <- library.songs, do: work_of(held))

  defp issued(manifestation_id, date) do
    {:ok, %{res: span}} =
      Catalog.create_named_res(:time_span, %{nomen_string: date, provenance: :automatic})

    {:ok, _} =
      Catalog.associate(
        manifestation_id,
        span.id,
        "time-of-publication-or-manufacture",
        :automatic
      )
  end

  defp arrival_day(work_id) do
    Repo.one!(
      from a in subquery(Entries.arrival_days()),
        where: a.res_id == ^work_id,
        select: a.value
    )
  end

  defp arrived_on(day), do: length(ids_in(%{"arrived" => day}))

  defp ids_in(params) do
    {:ok, query} = Query.parse("everything", params)
    Entries.ids(query, 100)
  end

  defp item_of(manifestation_id) do
    [item | _rest] = Catalog.digital_items_of(manifestation_id)

    item.id
  end
end
