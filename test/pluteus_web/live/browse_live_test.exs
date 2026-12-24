defmodule PluteusWeb.BrowseLiveTest do
  @moduledoc "The browse modes as rendered: doors, counts, narrowing and reachability."

  use PluteusWeb.ConnCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Ecto.Query, only: [from: 2]
  import Pluteus.IngestFixtures

  alias Pluteus.Annotations
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Dedup
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.MusicFixtures
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Generate
  alias Pluteus.Presentation.Registry
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias Pluteus.Workers.GeneratePresentationAsset
  alias PluteusWeb.Chrome

  setup %{conn: conn} do
    %{conn: conn |> through_proxy(a_subject()) |> on_a_surface()}
  end

  describe "§12.3. Reaching a holding does not tear down what is playing" do
    test "a row reaches its holding by live navigation", %{conn: conn} do
      work = holding("television_series")

      {:ok, live, _html} = live(conn, ~p"/everything?#{[category: "television_series"]}")

      assert {:error, {:live_redirect, %{to: to}}} =
               live |> element(~s{a[href="/works/#{work}"]}) |> render_click()

      assert to == "/works/#{work}"
    end

    test "a holding reached that way answers for its own kind", %{conn: conn} do
      work = holding("television_series")

      {:ok, live, _html} = live(conn, ~p"/everything?#{[category: "television_series"]}")

      assert {:ok, _page, html} =
               live
               |> element(~s{a[href="/works/#{work}"]})
               |> render_click()
               |> follow_redirect(Plug.Conn.put_req_header(conn, "accept", "text/html"))

      assert html =~ "a television_series"
    end
  end

  describe "§12.1. A holding opens on the surface its category is presented on" do
    test "a row opens a moving image in the player, and a text in the reader",
         %{conn: conn} do
      video = named("A home video", "home_video")
      letter = named("A letter", "document")

      {:ok, _live, html} = live(conn, ~p"/everything?#{[category: "home_video,document"]}")

      assert html =~ ~s|href="/works/#{video}/play"|
      assert html =~ ~s|href="/works/#{letter}/read"|
      refute html =~ ~s|href="/works/#{video}"|
      refute html =~ ~s|href="/works/#{letter}"|
    end

    test "a search result opens where its row would", %{conn: conn} do
      video = named("A home video", "home_video")

      {:ok, _live, html} = live(conn, ~p"/search?#{[q: "home video"]}")

      assert html =~ ~s|href="/works/#{video}/play"|
    end

    test "a holding nothing has categorized opens on its page", %{conn: conn} do
      uncategorized = named("Something uncategorized", nil)

      {:ok, _live, html} = live(conn, ~p"/search?#{[q: "uncategorized"]}")

      assert html =~ ~s|href="/works/#{uncategorized}"|
    end

    test "every mode in the rail is reached the same way", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      for {mode, at} <- Chrome.addressed(), mode != "everything" do
        assert live |> element(~s{a[href="#{at}"]}) |> has_element?(),
               "the #{mode} mode is not linked at #{at}"
      end
    end
  end

  describe "§14.1. Every surface states which principal it is acting as" do
    test "a principal with no person and no username says so, with its role, in the rail and the top bar" do
      subject = a_subject()
      {:ok, principal} = Principals.create_principal(%{role: "member"})
      {:ok, _bound} = Principals.bind_identity(principal.id, issuer(), subject)

      conn = build_conn() |> through_proxy(subject) |> on_a_surface()
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#identity-rail-name", "No name")
      assert has_element?(live, "#identity-rail-summary", "Member")
      assert has_element?(live, ~s|#identity-top-bar-summary[aria-label="No name, Member"]|)
    end

    test "a principal with a username and no person is named by the username" do
      subject = a_subject()

      {:ok, principal} =
        Principals.create_principal(%{role: "administrator", username: "ada"})

      {:ok, _bound} = Principals.bind_identity(principal.id, issuer(), subject)

      conn = build_conn() |> through_proxy(subject) |> on_a_surface()
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#identity-rail-name", "ada")
      assert has_element?(live, "#identity-rail-summary", "Administrator")
    end

    test "the identity opens on the account, the notices and the presentation", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, ~s|#identity-rail a#rail-account[href="/account"]|)

      assert has_element?(
               live,
               ~s|#identity-rail a#rail-presentation[href="/account#presentation"]|
             )

      assert has_element?(live, ~s|#identity-rail a#rail-notices[href="/notices"]|)

      assert has_element?(
               live,
               ~s|#identity-rail #rail-theme[role="group"] #rail-theme-dark[data-modifier="theme"][data-context="dark"]|
             )

      assert has_element?(live, ~s|#rail-theme-light[data-context="light"]|)
    end
  end

  describe "The rail as the board draws it" do
    test "Home and Continue lead, Continue counting what is left off, with no row for what arrived",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, ~s|#mode-everything[aria-current="page"]|, "Home")
      assert has_element?(live, "#mode-continue", "Continue")
      refute has_element?(live, "#mode-continue-count")
      refute has_element?(live, "#mode-recently_added")
    end

    test "Recently added marks Home as the current place", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/recently-added")

      assert has_element?(live, ~s|#mode-everything[aria-current="page"]|)
    end

    test "each kind carries its outline glyph in its class's colour", %{conn: conn} do
      holding("film")

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#kind-rail-film svg path[d^='M4 5h16v14H4z']")
    end

    test "Findings says how many are to decide, or that nothing is", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#rail-findings-count", "Nothing to decide")
    end

    test "the rail's mark stands three books on a shelf", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#rail svg rect.fill-accent-solid[x='3'][y='5'][height='13']")
      assert has_element?(live, "#rail svg rect.fill-accent-deep[x='8'][y='7.5']")

      assert has_element?(
               live,
               "#rail svg rect.fill-on-accent-soft[transform='rotate(-14 15.35 11.9)']"
             )
    end

    test "a surface other than a player leaves the rail open until a person chooses",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      refute has_element?(live, "#shell[data-rail-narrow]")
      assert has_element?(live, ~s|#rail-collapse[aria-label="Hide names"]|)
      assert has_element?(live, ~s|#rail-expand[aria-label="Show names"]|)
    end
  end

  describe "Home lists what arrived most recently" do
    test "the newest arrivals lead Home, with every arrival one press away", %{conn: conn} do
      holding("film")

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#recent h2", "Recently added")
      assert has_element?(live, ~s|#recent-all[href="/recently-added"]|, "All 1")
    end
  end

  describe "§9.2. The gateway renders what the catalogue holds" do
    test "every kind the catalogue holds is a door carrying its count", %{conn: conn} do
      for _each <- 1..3, do: holding("photograph")
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "Photograph"
      assert html =~ "Document"
      assert html =~ "4 holdings"
    end

    test "a door leads to the narrowing it counts", %{conn: conn} do
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "/everything?category=photograph"
    end

    test "§9.5 the doors stand in the order of the counts they carry", %{conn: conn} do
      for _each <- 1..3, do: holding("photograph")
      holding("document")

      {:ok, live, _html} = live(conn, ~p"/everything")
      html = live |> element("section[aria-labelledby=kinds-heading]") |> render()

      {photographs, _length} = :binary.match(html, "/everything?category=photograph")
      {documents, _length} = :binary.match(html, "/everything?category=document")

      assert photographs < documents
    end

    test "an empty catalogue says so rather than drawing an empty band", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "Nothing held"
      assert html =~ "No dates recorded"
      assert html =~ "No one credited"
    end

    test "a narrowing is carried in the address and the surface follows it", %{conn: conn} do
      for _each <- 1..2, do: holding("photograph")
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything?category=photograph")

      assert html =~ "of 3 holdings"
      assert html =~ "Narrowed by"
    end

    test "§12.1 a row offers to play what is played, and nothing for what is read",
         %{conn: conn} do
      music = named("a song", "music_recording")
      document = named("a letter", "document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=music_recording")
      assert has_element?(live, ~s|button[phx-click="play"][phx-value-res="#{music}"]|)

      {:ok, live, _html} = live(conn, ~p"/everything?category=document")
      refute has_element?(live, ~s|button[phx-click="play"]|)
      refute has_element?(live, ~s|button[phx-value-res="#{document}"]|)
    end

    test "playing a film opens the player and starts it there, not in the bar",
         %{conn: conn} do
      film = named("Duck and Cover", "film")

      {:ok, live, _html} = live(conn, ~p"/everything?category=film")

      assert {:error, {:live_redirect, %{to: to}}} =
               live |> element(~s|button[phx-value-res="#{film}"]|) |> render_click()

      assert to == ~p"/works/#{film}/play?playing=true"
    end

    test "§12.1 narrowing to a photograph renders a grid of tiles", %{conn: conn} do
      photo = named("A photograph", "photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?category=photograph")

      assert html =~ ~s|href="/works/#{photo}/view"|
      refute html =~ ~s|href="/works/#{photo}"|
    end

    test "§12.1 a tile is as wide as the shape its box reserves (§20 criterion 28)", %{
      conn: conn
    } do
      for _each <- 1..3, do: named("A photograph", "photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?category=photograph")

      assert html =~ "flex: 1.5 0 0%"
      assert html =~ "aspect-ratio: 1.5"
    end

    test "photographs and home video are one grid, each tile opening where its kind is presented",
         %{conn: conn} do
      photo = named("A photograph", "photograph")
      video = named("A birthday", "home_video")

      {:ok, live, _html} = live(conn, ~p"/everything?category=home_video,photograph")

      assert has_element?(live, ~s|#tile-#{photo}[href="/works/#{photo}/view"]|)
      assert has_element?(live, ~s|#tile-#{video}[href="/works/#{video}/play"]|)
      refute has_element?(live, "#row-#{video}")
    end

    test "§17.6 each tile carries its position in what is shown and of how many there are",
         %{conn: conn} do
      [first, second] = for name <- ["A", "B"], do: named("#{name} photograph", "photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph")

      for {id, at} <- [{first, 1}, {second, 2}] do
        assert has_element?(live, ~s|#tile-#{id}[aria-describedby="position-of-#{id}"]|)
        assert has_element?(live, "#position-of-#{id}", "#{at} of 2")
      end
    end

    test "A.9.3 A.8.8 a tile says what it does not hold, under the marker for its state", %{
      conn: conn
    } do
      photo = named("A photograph", "photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph")

      assert has_element?(live, "#absent-on-#{photo}", "Date: not yet examined")
      assert has_element?(live, "#absent-on-#{photo}", "Shape: not yet examined")
      assert has_element?(live, "#absent-on-#{photo} svg")
    end

    test "the surface is headed by what it is showing", %{conn: conn} do
      named("A photograph", "photograph")
      named("A letter", "document")

      {:ok, _live, html} = live(conn, ~p"/everything?category=photograph,document")

      assert html =~ "Documents and photographs"
      refute html =~ "Documents and Photographs"
      refute html =~ ">Everything</h1>"
    end

    test "a kind that is read keeps its rows", %{conn: conn} do
      letter = named("A letter", "document")

      {:ok, _live, html} = live(conn, ~p"/everything?category=document")

      assert html =~ ~s|href="/works/#{letter}/read"|
    end

    test "an axis nothing narrows by is answered, not crashed into", %{conn: conn} do
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?language=en")

      assert html =~ "No narrowing by language"
    end

    test "a looked-at choice the surface does not offer is refused by its name", %{conn: conn} do
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?looked=yes")

      assert html =~ "Looked at: no choice called yes"
    end

    test "a kind the registry does not name is refused, not answered", %{conn: conn} do
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?category=sculpture")

      assert html =~ "No kind called sculpture"
    end
  end

  describe "Narrowing: the values recede, the rows take over, the choice becomes a chip" do
    test "the doors give way to rows naming each holding", %{conn: conn} do
      named("A letter home", "document")

      {:ok, _live, html} = live(conn, ~p"/everything?category=document")

      assert html =~ "A letter home"
      refute html =~ "Unfinished"
    end

    test "A.9.3 each narrowing is a chip in the rail", %{conn: conn} do
      holding("document")

      {:ok, live, html} = live(conn, ~p"/everything?category=document")

      assert html =~ "Narrowed by"

      assert has_element?(
               live,
               ~s|button#narrowed-category-document[aria-label="Remove Documents"]|,
               "Documents"
             )

      assert has_element?(live, "#narrowed-category-document svg")
    end

    test "a narrowing by someone is a chip naming them, not their identifier", %{conn: conn} do
      work = holding("album")
      :ok = Credits.record({:work, work}, :artist, [{"Miles Davis", nil}])
      artist = Credits.artist_for("Miles Davis", nil).id

      {:ok, live, _html} = live(conn, ~p"/everything?#{[person: artist]}")

      assert has_element?(live, "#narrowed-person-#{artist} span[dir=auto]", "Miles Davis")

      assert has_element?(
               live,
               ~s|#narrowed-person-#{artist}[aria-label="Remove #{isolated("Miles Davis")}"]|
             )

      refute has_element?(live, "#narrowed-person-#{artist}", artist)
    end

    test "someone credited whose every name is another's own is refused, not shown by " <>
           "their identifier",
         %{conn: conn} do
      work = holding("album")
      :ok = Credits.record({:work, work}, :artist, [{"Miles Davis", nil}])
      artist = Credits.artist_for("Miles Davis", nil).id
      {:ok, %{res: someone}} = Catalog.create_named_res(:person, "Someone else")

      Repo.update_all(
        from(n in Nomen, where: n.res_id == ^artist),
        set: [assigner_id: someone.id, assigner_kind: :person]
      )

      assert_raise Resolution.NoNomenError, ~r/#{artist}/, fn ->
        live(conn, ~p"/everything?#{[person: artist]}")
      end
    end

    test "a chip removes its own value and leaves the others", %{conn: conn} do
      holding("document")
      holding("photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=document,photograph")

      live |> element("#narrowed-category-document") |> render_click()
      assert_patch(live, "/everything?category=photograph")
    end

    test "removing the last narrowing leads back to the unnarrowed mode", %{conn: conn} do
      holding("document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=document")

      live |> element("#narrowed-category-document") |> render_click()
      assert_patch(live, "/everything")
    end

    test "a chip the rail did not draw cannot be removed", %{conn: conn} do
      holding("document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=document")
      Process.flag(:trap_exit, true)

      assert {{%ArgumentError{message: message}, _stack}, _call} =
               catch_exit(
                 render_click(live, "remove-facet", %{"axis" => "category", "choice" => "scan"})
               )

      assert message =~ "not something this surface is narrowed by"
    end

    test "a narrowing holding nothing says so", %{conn: conn} do
      holding("document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")

      assert has_element?(live, "#rows-none", "No matches")
    end

    test "§5.3 a row whose kind nothing records says so where the kind would have gone",
         %{conn: conn} do
      commentary = dated(named("Blade Runner, commentary", nil), "1982")

      {:ok, live, _html} = live(conn, ~p"/everything?decade=1980s")

      assert has_element?(live, "#row-#{commentary}", "Blade Runner, commentary")
      assert has_element?(live, "#row-#{commentary}", "No kind recorded")
    end

    test "the heading says what is shown and when it was made", %{conn: conn} do
      dated(holding("scan"), "1943")

      {:ok, live, _html} = live(conn, ~p"/everything?category=scan&decade=1940s")
      assert has_element?(live, "h1", "Scans from the 1940s")

      {:ok, live, _html} = live(conn, ~p"/everything?decade=1940s,none")
      assert has_element?(live, "h1", "Everything from the 1940s or undated")

      {:ok, live, _html} = live(conn, ~p"/everything?decade=none")
      assert has_element?(live, "h1", "Everything with no date recorded")
    end

    test "the standing says how many credit nobody and the order they are in",
         %{conn: conn} do
      holding("scan")
      credited = holding("scan")
      :ok = Credits.record({:work, credited}, :artist, [{"Eleanor", nil}])

      {:ok, live, _html} = live(conn, ~p"/everything?category=scan")

      assert has_element?(live, "#rows-standing", "1 with nobody credited")
      assert has_element?(live, "#rows-standing", "in catalogue order")

      {:ok, live, _html} = live(conn, ~p"/recently-added")
      assert has_element?(live, "#rows-standing", "most recently arrived first")
    end

    test "the facets beside the results are toggles, pressed where the query carries them",
         %{conn: conn} do
      dated(holding("scan"), "1943")
      holding("photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=scan")

      for axis <- ~w(category decade person place) do
        assert has_element?(live, ~s|#facet-#{axis}[role="group"]|)
      end

      assert has_element?(live, ~s|button#facet-category-scan[aria-pressed="true"]|, "Scans")

      assert has_element?(
               live,
               ~s|button#facet-category-photograph[aria-pressed="false"]|,
               "Photographs"
             )

      assert has_element?(live, "#facet-category-scan", "1")

      [[first] | _rest] =
        Regex.scan(~r/<button[^>]*id="facet-category-([a-z_]+)"/, render(live),
          capture: :all_but_first
        )

      assert first == "scan"
      assert has_element?(live, "#facet-decade-1940s", "1940s")

      assert has_element?(live, "#facet-place", "None recorded")
    end

    test "pressing a toggle adds its value, and pressing it again takes it off",
         %{conn: conn} do
      holding("scan")
      holding("photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=scan")

      live |> element("#facet-category-photograph") |> render_click()
      assert_patch(live, "/everything?category=photograph%2Cscan")

      live |> element("#facet-category-scan") |> render_click()
      assert_patch(live, "/everything?category=photograph")
    end

    test "a value the surface did not offer cannot be pressed", %{conn: conn} do
      holding("scan")

      {:ok, live, _html} = live(conn, ~p"/everything?category=scan")
      Process.flag(:trap_exit, true)

      assert {{%ArgumentError{message: message}, _stack}, _call} =
               catch_exit(
                 render_click(live, "toggle-facet", %{"axis" => "category", "choice" => "album"})
               )

      assert message =~ "not a value this surface offers"
    end

    test "the unnarrowed surface carries no chips", %{conn: conn} do
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything")

      refute html =~ "Narrowed by"
      assert html =~ "Unfinished"
    end
  end

  describe "§14.3. The door about looking carries no figure" do
    test "it is shown and states no number", %{conn: conn} do
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "Not looked at"
    end

    test "it opens onto what the person asking has not looked at", %{conn: conn} do
      photo = holding("photograph")

      {:ok, live, _html} = live(conn, ~p"/everything")
      assert has_element?(live, ~s|a[href="/everything?looked=no"]|, "Not looked at")

      {:ok, live, _html} = live(conn, ~p"/everything?looked=no")

      assert has_element?(live, "#tile-#{photo}")
      assert has_element?(live, "#narrowed-looked-no", "Not looked at")
      refute has_element?(live, "#narrowed-looked-no", "by you")
    end
  end

  describe "§17.3. A door renders as whatever is actually behind it" do
    test "one with somewhere to go and something behind it is a link", %{conn: conn} do
      an_open_candidate()

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, ~s|a[href="/findings"]|, "Needs a decision")
    end

    test "one with somewhere to go and nothing behind it is disabled and says why",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "button[disabled]", "Needs a decision")
      refute has_element?(live, ~s|a[href="/findings"]|, "Needs a decision")
    end

    test "an axis's absence opens the holdings recording nothing on it", %{conn: conn} do
      undated = holding("photograph")
      dated(holding("document"), "1943")

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, ~s|a[href="/everything?decade=none"]|, "No date recorded")

      {:ok, live, _html} = live(conn, ~p"/everything?decade=none")

      assert has_element?(live, "#tile-#{undated}")
      refute has_element?(live, "a", "a document")
      assert has_element?(live, "#narrowed-decade-none", "Undated")
    end

    test "No kind recorded opens the holdings no kind is recorded for", %{conn: conn} do
      unkinded = named("A commentary", nil)
      holding("document")

      {:ok, live, _html} = live(conn, ~p"/everything")
      assert has_element?(live, ~s|a[href="/everything?category=none"]|, "No kind recorded")

      {:ok, live, html} = live(conn, ~p"/everything?category=none")

      assert has_element?(live, "#row-#{unkinded}")
      refute html =~ "a document"
    end

    test "each door carries the glyph of what kind of unfinished it is", %{conn: conn} do
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything")

      [door] = Regex.run(~r|<a[^>]*id="door-no-date-recorded".*?</a>|s, html)
      assert door =~ "<svg"
    end

    test "each shut door states the absence its own figure measures", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(
               live,
               ~s|button#door-not-looked-at[aria-describedby="door-not-looked-at-why"]|
             )

      assert has_element?(live, "#door-not-looked-at-why", "Everything looked at")

      for door <- ~w(unverified no-date-recorded no-kind-recorded needs-a-decision) do
        assert has_element?(live, "button#door-#{door}[disabled]", "0")
        refute has_element?(live, "#door-#{door}-why")
      end
    end
  end

  describe "§9.3, §17.3. An axis that cannot answer is named and says why" do
    test "each inert axis is named with its own reason", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#inert-language-heading", "Languages")
      assert has_element?(live, "#inert-language", "None recorded")
    end

    test "an axis that can answer opens a band of its own", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "By decade"
      assert html =~ "By person and place"
    end

    test "where nothing records a place, the band says so of what is held", %{conn: conn} do
      holding("photograph")
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "No place recorded"
    end

    test "a place recorded is offered with every place containing it", %{conn: conn} do
      photo = holding("photograph")
      holding("document")
      {grand_rapids, michigan} = placed!(photo)

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#places-band-#{grand_rapids}", "Grand Rapids")
      assert has_element?(live, "#places-band-#{michigan}", "Michigan")
      assert has_element?(live, "#places-band-none", "No place recorded")

      {:ok, live, _html} = live(conn, ~p"/everything?#{[place: michigan]}")

      assert has_element?(live, "#tile-#{photo}")
      refute has_element?(live, "a", "a document")
      assert has_element?(live, "#narrowed-place-#{michigan}", "Michigan")
    end

    test "the holdings crediting nobody are not offered as a narrowing", %{conn: conn} do
      holding("photograph")
      credited = holding("album")
      :ok = Credits.record({:work, credited}, :artist, [{"Miles Davis", nil}])

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, ~s|a[id^="people-band-"]|, "Miles Davis")
      refute has_element?(live, "#people-band-none")
      refute has_element?(live, ~s|a[href="/everything?person=none"]|)

      {:ok, _live, html} = live(conn, ~p"/everything?person=none")
      assert html =~ "No narrowing to nobody credited"
    end

    test "the people the band leaves out are a link to People", %{conn: conn} do
      for name <- ~w(Ann Ben Cy Dee Eve) do
        work = holding("album")
        :ok = Credits.record({:work, work}, :artist, [{name, nil}])
      end

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, ~s|a#people-band-more[href="/people"]|, "1 more")
    end

    test "below the rail's breakpoint four kinds stand for the band and the rest are one press on",
         %{conn: conn} do
      for kind <- ~w(photograph scan document album film) do
        holding(kind)
      end

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#kinds li", "Films")
      assert has_element?(live, ~s|#kinds li.max-md\\:hidden|)
      assert has_element?(live, ~s|button#every-kind[aria-controls="kinds"]|, "Every kind")

      live |> element("#every-kind") |> render_click()

      refute has_element?(live, ~s|#kinds li.max-md\\:hidden|)
      refute has_element?(live, "#every-kind")
    end

    test "a kind's bar is its share of everything held", %{conn: conn} do
      for _each <- 1..3, do: holding("photograph")
      holding("document")

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, ~s|#kind-photograph span[style="width: 75%"]|)
      assert has_element?(live, ~s|#kind-document span[style="width: 25%"]|)
    end

    test "the kinds band says what order it is in", %{conn: conn} do
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "Most held first"
    end

    test "the place axis does not claim the household holds nothing", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/everything")

      refute html =~ "no places"
    end
  end

  describe "§9.2. Every mode the chrome names is a link to its surface" do
    test "every mode has a surface, a link in the tab bar, and a link from the rail or from Home",
         %{conn: conn} do
      holding("film")

      {:ok, live, _html} = live(conn, ~p"/everything")

      for {slug, _noun, _glyph, at} <- Chrome.modes() do
        assert at, "#{slug} has no surface"
        assert has_element?(live, ~s|a#tab-#{slug}[href="#{at}"]|)

        assert has_element?(live, ~s|a#mode-#{slug}[href="#{at}"]|) or
                 has_element?(live, ~s|#recent a#recent-all[href="#{at}"]|),
               "#{slug} is reached from neither the rail nor Home"
      end
    end

    test "the rail lists the kinds held grouped by class, not by how many are held", %{conn: conn} do
      for _album <- 1..3, do: holding("album")
      for _photograph <- 1..2, do: holding("photograph")
      holding("film")

      assert Chrome.library() == [{"film", 1}, {"album", 3}, {"photograph", 2}]

      {:ok, live, _html} = live(conn, ~p"/everything")

      rail = live |> element("#rail-library") |> render()

      [film, album, photograph] =
        for kind <- ~w(film album photograph), do: :binary.match(rail, "kind-rail-#{kind}")

      assert film < album and album < photograph
    end

    test "every mode the chrome names is one the registry holds" do
      named = for {slug, _n, _g, _at} <- Chrome.modes(), do: slug

      assert Enum.sort(named) == Enum.sort(Surfaces.browse_modes())
    end

    test "§9.2 every mode is reachable at phone width too", %{conn: conn} do
      with_a_surface = for {slug, _n, _g, _at} <- Chrome.modes(), do: slug
      {across, more} = Chrome.tabs()

      assert [_, _, _, _] = across

      {:ok, live, _html} = live(conn, ~p"/everything")

      for slug <- with_a_surface do
        assert slug in Enum.map(across ++ more, &elem(&1, 0)),
               "#{slug} has a surface but no tab, so it cannot be reached on a phone"

        assert has_element?(live, ~s|nav[aria-label="Modes"] a#tab-#{slug}|)
      end

      assert has_element?(live, "#tab-more summary", "More")

      {:ok, live, _html} = live(conn, ~p"/sets")
      assert has_element?(live, ~s|#tab-more a#tab-sets[aria-current="page"]|)
    end

    test "Sets holds what gathers others, and says so", %{conn: conn} do
      release = a_release()
      letter = named("A letter", "document")

      {:ok, _live, html} = live(conn, ~p"/sets")

      assert html =~ ~s|href="/works/#{release}/play"|
      refute html =~ ~s|href="/works/#{letter}|
      assert html =~ "of 1 holding"
    end

    test "People lists the agents, each at its own address", %{conn: conn} do
      MusicFixtures.library!()

      {:ok, _live, html} = live(conn, ~p"/people")

      assert html =~ "Miles Davis"
      assert html =~ ~s|href="/artists/|
    end

    test "§9.2 Places lists every place, and maps the places of capture the gazetteer positions",
         %{conn: conn} do
      {grand_rapids, michigan} = placed!(named("A photograph", "photograph"))
      positioned!(grand_rapids, 4_994_358, {42.96336, -85.66809})

      garden =
        Pluteus.Actor.as(Principals.system!().id, fn ->
          {:ok, %{res: garden}} =
            Catalog.create_named_res(:place, %{
              nomen_string: "The back garden",
              provenance: :local
            })

          {:ok, _} =
            Catalog.associate(
              named("Another", "photograph"),
              garden.id,
              "place-of-capture",
              :local
            )

          garden.id
        end)

      _nowhere = named("A third", "photograph")

      {:ok, live, _html} =
        conn |> Plug.Conn.put_req_header("accept", "text/html") |> live(~p"/places")

      assert has_element?(live, "#places-said", "3 places · 2 of 3 holdings with a place")

      for place <- [grand_rapids, michigan, garden] do
        assert has_element?(live, ~s|#places-list-#{place}[href="/places?place=#{place}"]|)
      end

      assert has_element?(live, ~s|#places-map-#{grand_rapids}[cx="-85.66809"][cy="-42.96336"]|)
      refute has_element?(live, "#places-map-#{michigan}")
      refute has_element?(live, "#places-map-#{garden}")

      assert has_element?(
               live,
               "#places-map-caption",
               "1 of 2 places · 1 with no known position"
             )

      assert has_element?(live, "#places-none", "1 holding")
      assert render(live) =~ "with no place recorded"

      live |> element("#places-list-#{grand_rapids}") |> render_click()

      assert render(live) =~ "A photograph"
      refute render(live) =~ "A third"
    end

    test "spec-07 §4.1 the Places address answers the places themselves where no page is asked for",
         %{conn: conn} do
      {grand_rapids, _michigan} = placed!(named("A photograph", "photograph"))

      page =
        conn
        |> Plug.Conn.put_req_header("accept", "application/json")
        |> get("/places")
        |> json_response(200)

      assert grand_rapids in Enum.map(page["items"], & &1["id"])
    end

    test "Recently added puts what arrived last first", %{conn: conn} do
      _first = named("An early letter", "document")
      _second = named("A later letter", "document")

      {:ok, _live, html} = live(conn, ~p"/recently-added")

      assert html =~ "Recently added"
      assert html =~ "An early letter"
      assert html =~ "A later letter"
    end
  end

  describe "§17.6. A list is shown further by a control of its own" do
    test "the foot says how much is shown and offers the next step, which widens the window " <>
           "and focuses the first entry it brought",
         %{conn: conn} do
      [first, second, third, fourth, fifth] =
        for n <- 1..5, do: named("Letter #{n}", "document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=document&shown=2")

      assert has_element?(live, "#row-#{first}")
      assert has_element?(live, "#row-#{second}")
      refute has_element?(live, "#row-#{third}")

      assert has_element?(live, "#rows-further-said", "2 of 5 holdings shown")
      assert has_element?(live, "#position-of-#{second}", "2 of 2")

      assert has_element?(
               live,
               ~s|#rows-further-next[aria-describedby="rows-further-said"]|,
               "Next 3"
             )

      live |> element("#rows-further-next") |> render_click()

      assert_patch(live, "/everything?category=document&shown=5")
      assert_push_event(live, "focus-entry", %{id: id})
      assert id == "row-#{third}"

      assert has_element?(live, "#row-#{fourth}")
      assert has_element?(live, "#row-#{fifth}")
      assert has_element?(live, "#position-of-#{third}", "3 of 5")
      refute has_element?(live, "#rows-further")
    end

    test "a step is sixty where more than sixty are left, and sixty are shown at first",
         %{conn: conn} do
      for n <- 1..62, do: named("Letter #{n}", "document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=document&shown=1")

      assert has_element?(
               live,
               ~s|#rows-further-next[href="/everything?category=document&shown=61"]|,
               "Next 60"
             )

      {:ok, first, _html} = live(conn, ~p"/everything?category=document")

      assert has_element?(first, "#rows-further-said", "60 of 62 holdings shown")
      assert has_element?(first, "#rows-further-next", "Next 2")
    end

    test "a grid of pictures is shown further, and focus goes to the first new tile",
         %{conn: conn} do
      [_first, second, third] = for n <- 1..3, do: named("Photograph #{n}", "photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph&shown=2")

      assert has_element?(live, "#position-of-#{second}", "2 of 2")

      live |> element("#rows-further-next") |> render_click()

      assert_push_event(live, "focus-entry", %{id: id})
      assert id == "tile-#{third}"
    end

    test "the selection's box takes the rows the window shows", %{conn: conn} do
      for n <- 1..3, do: named("Letter #{n}", "document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=document&shown=2")
      live |> element("#select-toggle") |> render_click()

      assert has_element?(live, ~s|label[for="select-all"]|, "Select all 2")

      live |> element("#rows-further-next") |> render_click()

      assert has_element?(live, ~s|label[for="select-all"]|, "Select all 3")
    end

    test "a narrowing starts the window again", %{conn: conn} do
      for n <- 1..3, do: named("Letter #{n}", "document")
      holding("photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=document&shown=2")

      live |> element("#facet-category-photograph") |> render_click()

      assert_patch(live, "/everything?category=document%2Cphotograph")
    end

    test "a window that is not a count is refused, not guessed at", %{conn: conn} do
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything?category=document&shown=ten")

      assert html =~ "ten is not a count"
      refute html =~ "rows-standing"
    end

    test "search results are shown further the same way", %{conn: conn} do
      [_first, _second, third] = for n <- 1..3, do: named("Letter #{n}", "document")

      {:ok, live, _html} = live(conn, ~p"/search?q=Letter&shown=2")

      assert has_element?(live, "#search-further-said", "2 of 3 holdings shown")

      live |> element("#search-further-next") |> render_click()

      assert_patch(live, "/search?q=Letter&shown=3")
      assert_push_event(live, "focus-entry", %{id: id})
      assert id == "row-#{third}"
      refute has_element?(live, "#search-further")
    end
  end

  describe "§4.4, spec-07 §3.4. A surface is the requesting principal's own, and declared" do
    test "a request carrying no principal is refused rather than rendered" do
      refused = get(build_conn() |> on_a_surface(), ~p"/everything")

      assert refused.status in 401..403
    end

    test "a device that has declared no surface is asked before anything renders" do
      asked = get(through_proxy(build_conn(), a_subject()), ~p"/everything")

      assert redirected_to(asked) =~ "/surface"
      assert redirected_to(asked) =~ "everything"
    end
  end

  describe "§14.1. The principal is stated by the person they are" do
    test "a principal with a person of their own is named by that person" do
      subject = a_subject()
      {:ok, %{res: person}} = Catalog.create_named_res(:person, "Ada Lovelace")
      {:ok, principal} = Principals.create_principal(%{role: "member", person_id: person.id})
      {:ok, _bound} = Principals.bind_identity(principal.id, issuer(), subject)

      conn = build_conn() |> through_proxy(subject) |> on_a_surface()
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#identity-rail-name", "Ada Lovelace")
    end
  end

  describe "§11.2, §5.2. A picture is drawn once it is held, and its state said until then" do
    test "a photograph's tile says its picture is being made, and draws it once made",
         %{conn: conn} do
      photo = placed_from_inbox!("photos/#{unique_prefix()}/IMG_0001.png", media!(:png))
      borne = manifestation_of(photo)
      picture = "#picture-#{photo}"

      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph")

      assert has_element?(live, ~s|#{picture}-absent[data-state="not_yet_examined"]|)
      refute has_element?(live, "img#{picture}")

      assert [%{args: %{"subject_id" => ^borne, "profile" => "image-640"} = args}] =
               all_enqueued(worker: GeneratePresentationAsset)

      :ok = perform_job(GeneratePresentationAsset, args)
      made = Presentation.get(borne, "image-640")
      on_exit(fn -> Storage.delete(made.location) end)

      assert has_element?(
               live,
               ~s|img#{picture}[src="/manifestations/#{borne}/presentation/image-640"]|
             )

      refute has_element?(live, "#{picture}-absent")
    end

    test "§11.3 a moving image's tile is its key frame", %{conn: conn} do
      film =
        placed_from_inbox!(
          "home video/#{unique_prefix()}/birthday.mkv",
          media!(:ffv1, duration: 11)
        )

      borne = manifestation_of(film)
      key_frame = Registry.key_frame()["name"]

      {:ok, live, _html} = live(conn, ~p"/everything?category=home_video")

      assert has_element?(live, ~s|#picture-#{film}-absent[data-state="not_yet_examined"]|)

      assert [%{args: %{"subject_id" => ^borne, "profile" => ^key_frame}}] =
               all_enqueued(worker: GeneratePresentationAsset)
    end

    test "a picture a tool could not make is said to have failed, and is not asked for",
         %{conn: conn} do
      photo = placed_from_inbox!("photos/#{unique_prefix()}/IMG_0002.png", media!(:png))
      borne = manifestation_of(photo)
      {:ok, declared} = Registry.profile("image-640")
      {tool, version} = Generate.tool(declared)
      {:ok, tool_version} = Annotations.record_tool_version(tool, version)

      Ingest.record_finding(%{
        stage: :normalize,
        kind: "derivative_not_generated",
        permanent: false,
        detail: %{subject: borne, profile: "image-640", ordinal: 0},
        input_id: borne,
        tool_version_id: tool_version.id
      })

      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph")

      assert has_element?(live, ~s|#picture-#{photo}-absent[data-state="attempted_failed"]|)
      refute has_element?(live, "img#picture-#{photo}")
      assert all_enqueued(worker: GeneratePresentationAsset) == []
    end
  end

  defp holding(category), do: named("a #{category}", category)

  defp placed_from_inbox!(path, bytes) do
    inbox = inbox!()
    drop!(inbox, path, bytes)

    [id] = inbox |> acquire_settled!() |> acquired()
    place_all!(inbox)
    Normalize.normalize_due(fn _class -> nil end)

    id |> Ingest.get_acquisition!() |> Map.fetch!(:digital_item_id) |> Catalog.work_of()
  end

  defp manifestation_of(work_id) do
    [expression | _rest] = Catalog.expressions_of(work_id)
    [manifestation | _more] = Catalog.manifestations_of(expression.id)

    manifestation.id
  end

  defp an_open_candidate do
    {:ok, principal} = Principals.create_principal(%{role: "member"})

    [one, other] =
      for name <- ["a letter", "the same letter"] do
        [expression] = name |> named("document") |> Catalog.expressions_of()
        [manifestation] = Catalog.manifestations_of(expression.id)
        manifestation.id
      end

    {:ok, candidate} = Dedup.propose(one, other, principal.id)

    candidate
  end

  defp a_release do
    release = named("A release", "album")
    track = named("A track", "music_recording")

    [gathering | _rest] = Catalog.expressions_of(release)
    [gathered | _more] = Catalog.expressions_of(track)

    {:ok, _} = Catalog.aggregate(gathering.id, gathered.id)

    release
  end

  defp named(name, category) do
    {:ok, %{work: work}} =
      Catalog.create_work(%{nomen_string: name, provenance: :automatic})

    if category,
      do: {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)

    work.id
  end

  defp positioned!(place_id, geonameid, {latitude, longitude}) do
    Pluteus.Corpus.Repo.query!(
      """
      INSERT INTO geonames.places
        (geonameid, name, latitude, longitude, feature_class, feature_code, country_code)
      VALUES ($1, 'A place', $2, $3, 'P', 'PPL', 'US')
      """,
      [geonameid, latitude, longitude]
    )

    Repo.insert!(%Pluteus.Matching.PlaceKey{geonameid: geonameid, place_id: place_id})
  end

  defp placed!(work_id) do
    Pluteus.Actor.as(Principals.system!().id, fn ->
      {:ok, %{res: michigan}} =
        Catalog.create_named_res(:place, %{nomen_string: "Michigan", provenance: :automatic})

      {:ok, %{res: grand_rapids}} =
        Catalog.create_named_res(:place, %{nomen_string: "Grand Rapids", provenance: :automatic})

      {:ok, _} = Catalog.associate(grand_rapids.id, michigan.id, "place-within-place", :automatic)
      {:ok, _} = Catalog.associate(work_id, grand_rapids.id, "place-of-capture", :automatic)

      {grand_rapids.id, michigan.id}
    end)
  end

  defp dated(work_id, date) do
    [expression | _rest] = Catalog.expressions_of(work_id)
    [manifestation | _more] = Catalog.manifestations_of(expression.id)

    {:ok, %{res: span}} =
      Catalog.create_named_res(:time_span, %{nomen_string: date, provenance: :automatic})

    {:ok, _} =
      Catalog.associate(
        manifestation.id,
        span.id,
        "time-of-publication-or-manufacture",
        :automatic
      )

    work_id
  end
end
