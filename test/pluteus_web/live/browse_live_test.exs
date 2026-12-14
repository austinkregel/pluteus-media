defmodule PluteusWeb.BrowseLiveTest do
  @moduledoc """
  The first rendered browse mode (spec-10 §9.2, §9.3, §14.1, §17.3).

  The surface's own arithmetic is asserted in `Pluteus.BrowseTest` and the modules under
  it. What is asserted here is what a person is actually shown: that the counts reach the
  page, that an axis which cannot answer says why rather than appearing empty, that the
  modes without a surface cannot be followed, and that nothing reachable in the rail is
  unreachable at phone width.
  """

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
    # The player is a sticky child of the chrome, which survives a live navigation and
    # nothing else. So a row leading to a holding by a page load would stop the music, and
    # whether it does is a property of the link rather than of anything observable on the
    # page it lands on — which is why it is asserted on the link.
    test "a row reaches its holding by live navigation", %{conn: conn} do
      work = holding("television_series")

      {:ok, live, _html} = live(conn, ~p"/everything?#{[category: "television_series"]}")

      assert {:error, {:live_redirect, %{to: to}}} =
               live |> element(~s{a[href="/works/#{work}"]}) |> render_click()

      assert to == "/works/#{work}"
    end

    # Following it here is a fresh request rather than the socket message a browser sends,
    # because the harness re-establishes the connection — so what this covers is that the
    # row leads somewhere that renders, not the navigation a person makes. The session a
    # navigation actually mounts from is asserted in `PluteusWeb.EntityLiveTest`.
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
    # Opening a film on a page of facts about it, with the picture one more press away,
    # presents it as though it were a document. The row goes where the category is
    # presented, and only a category a page presents — a series listing its episodes —
    # opens on the page.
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
    test "a principal with no person of its own is said to be one, in the rail too",
         %{conn: conn} do
      # The rail and the top bar are two renderings of one statement, and the rail's had
      # no words for a principal without a person: it read "Acting as" and stopped.
      {:ok, live, _html} = live(conn, ~p"/everything")

      assert live |> element("#identity-principal") |> render() =~
               "Acting as a principal with no person of its own"

      assert has_element?(
               live,
               ~s|#identity-switch[aria-label="Acting as a principal with no person of its own. Switch principal."]|
             )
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

    # §9.5 has a surface say which order it is in, and it says it of the search surface:
    # a result carries no figure, so an unexplained order there reads as a ranking nobody
    # can check. A door band is ordered too, and every door prints the count it is ordered
    # on, so what the order is made of is readable from the doors themselves.
    test "the doors stand in the order of the counts they carry", %{conn: conn} do
      for _each <- 1..3, do: holding("photograph")
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything")

      {photographs, _length} = :binary.match(html, "/everything?category=photograph")
      {documents, _length} = :binary.match(html, "/everything?category=document")

      assert photographs < documents
    end

    test "an empty catalogue says so rather than drawing an empty band", %{conn: conn} do
      # Every band, not one: a band that drops its empty rendering draws a heading over
      # nothing, which reads as a surface still loading rather than one with no answer.
      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "Nothing is held, so there are no kinds to go by."
      assert html =~ "Nothing here states when it was made."
      assert html =~ "Nothing here credits anybody."
    end

    test "a narrowing is carried in the address and the surface follows it", %{conn: conn} do
      for _each <- 1..2, do: holding("photograph")
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything?category=photograph")

      assert html =~ "of 3 holdings"
      assert html =~ "Narrowed by"
    end

    # §12.1 gives each category one primary surface, and only three of them run a medium
    # against a clock. A document is read, so a control offering to start it is offering
    # something that does not exist.
    test "a row offers to play what is played, and nothing for what is read",
         %{conn: conn} do
      music = named("a song", "music_recording")
      document = named("a letter", "document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=music_recording")
      assert has_element?(live, ~s|button[phx-click="play"][phx-value-res="#{music}"]|)

      {:ok, live, _html} = live(conn, ~p"/everything?category=document")
      refute has_element?(live, ~s|button[phx-click="play"]|)
      refute has_element?(live, ~s|button[phx-value-res="#{document}"]|)
    end

    # The bar beneath the page has no picture, so a film it carried would be heard and not
    # seen.
    test "playing a film opens the player and starts it there, not in the bar",
         %{conn: conn} do
      film = named("Duck and Cover", "film")

      {:ok, live, _html} = live(conn, ~p"/everything?category=film")

      assert {:error, {:live_redirect, %{to: to}}} =
               live |> element(~s|button[phx-value-res="#{film}"]|) |> render_click()

      assert to == ~p"/works/#{film}/play?playing=true"
    end

    # §12.1 puts a photograph on a grid rather than in a list, and the tile leads to the
    # viewer rather than to the entity page, since the picture is what was pressed.
    test "narrowing to a photograph renders a grid of tiles", %{conn: conn} do
      photo = named("A photograph", "photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?category=photograph")

      assert html =~ ~s|href="/works/#{photo}/view"|
      refute html =~ ~s|href="/works/#{photo}"|
    end

    # §12.1 calls it a justified grid: a tile takes the width its own shape asks for, so
    # a row fills the page and everything in it stands the same height. The shape is
    # §20's figure for the category where nothing has measured the bytes (criterion 28).
    test "a tile is as wide as the shape its box reserves", %{conn: conn} do
      for _each <- 1..3, do: named("A photograph", "photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?category=photograph")

      assert html =~ "flex: 1.5 0 0%"
      assert html =~ "aspect-ratio: 1.5"
    end

    # A day a household browses is photographs and home video together: one grid, told
    # apart by glyph, each still opened where its own category is presented.
    test "photographs and home video are one grid, each tile opening where its kind is presented",
         %{conn: conn} do
      photo = named("A photograph", "photograph")
      video = named("A birthday", "home_video")

      {:ok, live, _html} = live(conn, ~p"/everything?category=home_video,photograph")

      assert has_element?(live, ~s|#tile-#{photo}[href="/works/#{photo}/view"]|)
      assert has_element?(live, ~s|#tile-#{video}[href="/works/#{video}/play"]|)
      refute has_element?(live, "#row-#{video}")
    end

    # §17.6: each entry carries its place in the rendered window and the size of the set.
    test "each tile carries its position in what is shown and of how many there are",
         %{conn: conn} do
      [first, second] = for name <- ["A", "B"], do: named("#{name} photograph", "photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph")

      for {id, at} <- [{first, 1}, {second, 2}] do
        assert has_element?(live, ~s|#tile-#{id}[aria-describedby="position-of-#{id}"]|)
        assert has_element?(live, "#position-of-#{id}", "#{at} of 2 shown, of 2 holdings")
      end
    end

    # A.9.3: a tile carries its absence state. A date nothing records and a shape nothing
    # measured are each said, under A.8.8's marker, rather than left for the reserved box
    # to pass off as the picture's own.
    test "a tile says what it does not hold, under the marker for its state", %{conn: conn} do
      photo = named("A photograph", "photograph")

      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph")

      assert has_element?(live, "#absent-on-#{photo}", "Date: not yet examined")
      assert has_element?(live, "#absent-on-#{photo}", "Shape: not yet examined")
      assert has_element?(live, "#absent-on-#{photo} svg")
    end

    # A surface headed with the mode's name while the rail says Photographs makes a
    # person read the chips to learn what they are looking at.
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
      # A surface that raised here would take the page down, and the client recovers
      # from that by reloading onto the same address.
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?language=en")

      assert html =~ "This cannot be gone through by language."
    end

    test "a kind the registry does not name is refused, not answered", %{conn: conn} do
      holding("photograph")

      {:ok, _live, html} = live(conn, ~p"/everything?category=sculpture")

      assert html =~ "nothing here of a kind called sculpture"
    end
  end

  describe "Narrowing: the values recede, the rows take over, the choice becomes a chip" do
    test "the doors give way to rows naming each holding", %{conn: conn} do
      named("A letter home", "document")

      {:ok, _live, html} = live(conn, ~p"/everything?category=document")

      assert html =~ "A letter home"
      refute html =~ "Unfinished"
    end

    test "each narrowing is a chip in the rail", %{conn: conn} do
      holding("document")

      {:ok, live, html} = live(conn, ~p"/everything?category=document")

      assert html =~ "Narrowed by"

      # A.9.3: a facet chip is a button, named as the kind's tile is and carrying its glyph.
      assert has_element?(
               live,
               ~s|button#narrowed-category-document[aria-label="Remove the facet Documents"]|,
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
               ~s|#narrowed-person-#{artist}[aria-label="Remove the facet #{isolated("Miles Davis")}"]|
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

      # Removing one value must leave the other narrowing in place, not drop the axis.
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

    test "a narrowing holding nothing says so and says how to widen it", %{conn: conn} do
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything?category=album")

      assert html =~ "Nothing is held that is all of these at once"
    end

    test "a row whose kind nothing records says so where the kind would have gone",
         %{conn: conn} do
      # Rendering nothing there is the failure §5.3 names: a second line left blank is
      # indistinguishable from one that did not render. The row is reached by decade,
      # because a kind nothing recorded is a value no narrowing can name.
      dated(named("Blade Runner, commentary", nil), "1982")

      {:ok, _live, html} = live(conn, ~p"/everything?decade=1980s")

      assert html =~ "Blade Runner, commentary"
      assert html =~ "not yet examined"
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
      assert has_element?(live, "#rows-standing", "in the order they were catalogued")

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

      # A pressed value's count is what the surface holds now, which pressing it gave.
      assert has_element?(live, "#facet-category-scan", "1")

      # What was chosen leads its group, though every other value's count is larger.
      [[first] | _rest] =
        Regex.scan(~r/<button[^>]*id="facet-category-([a-z_]+)"/, render(live),
          capture: :all_but_first
        )

      assert first == "scan"
      assert has_element?(live, "#facet-decade-1940s", "1940s")

      assert has_element?(
               live,
               "#facet-place",
               "No place is recorded for any of these 1 holding."
             )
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

      assert html =~ "Nothing you have looked at"
    end

    test "it opens onto what the person asking has not looked at", %{conn: conn} do
      photo = holding("photograph")

      {:ok, live, _html} = live(conn, ~p"/everything")
      assert has_element?(live, ~s|a[href="/everything?looked=no"]|, "Nothing you have looked at")

      {:ok, live, _html} = live(conn, ~p"/everything?looked=no")

      assert has_element?(live, "#select-#{photo}")
      assert has_element?(live, "#narrowed-looked-no", "Not looked at by you")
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
      # The defect this exists to prevent: the door knows there is nothing behind it and
      # renders a live link onto an empty surface anyway, which is a control for an
      # affordance that does not exist.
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

      assert has_element?(live, "#select-#{undated}")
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
      # Four doors shut for four reasons. A single reason would tell three of them wrong.
      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "There is nothing here you have not looked at."
      assert html =~ "Nothing is overdue for verification."
      assert html =~ "Everything held states when it was made."
      assert html =~ "No pair is waiting on a decision."
    end
  end

  describe "§9.3, §17.3. An axis that cannot answer is named and says why" do
    test "each inert axis is named with its own reason", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "None of these say what language they are in."
      assert html =~ "Languages"
    end

    test "an axis that can answer opens a band of its own", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "By when it was made"
      assert html =~ "By who and where"
    end

    test "where nothing records a place, the band says so of what is held", %{conn: conn} do
      holding("photograph")
      holding("document")

      {:ok, _live, html} = live(conn, ~p"/everything")

      assert html =~ "No place is recorded for any of these 2 holdings."
    end

    test "a place recorded is offered with every place containing it", %{conn: conn} do
      photo = holding("photograph")
      holding("document")
      {grand_rapids, michigan} = placed!(photo)

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, "#places-band-#{grand_rapids}", "Grand Rapids")
      assert has_element?(live, "#places-band-#{michigan}", "Michigan")
      assert has_element?(live, "#places-band-none", "No place recorded")

      # Narrowing by the containing place holds what was made anywhere in it.
      {:ok, live, _html} = live(conn, ~p"/everything?#{[place: michigan]}")

      assert has_element?(live, "#select-#{photo}")
      refute has_element?(live, "a", "a document")
      assert has_element?(live, "#narrowed-place-#{michigan}", "Michigan")
    end

    # Who made something is answered by the people a holding credits; the holdings
    # crediting nobody are no answer to it.
    test "the holdings crediting nobody are not offered as a narrowing", %{conn: conn} do
      holding("photograph")
      credited = holding("album")
      :ok = Credits.record({:work, credited}, :artist, [{"Miles Davis", nil}])

      {:ok, live, _html} = live(conn, ~p"/everything")

      assert has_element?(live, ~s|a[id^="people-band-"]|, "Miles Davis")
      refute has_element?(live, "#people-band-none")
      refute has_element?(live, ~s|a[href="/everything?person=none"]|)

      {:ok, _live, html} = live(conn, ~p"/everything?person=none")
      assert html =~ "There is no narrowing to the holdings with nobody credited."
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

      # Every kind is in the document; the fifth is not drawn at phone width until asked for.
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

      assert html =~ "Most held first."
    end

    test "the place axis does not claim the household holds nothing", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/everything")

      refute html =~ "no places"
    end
  end

  describe "§9.2. A mode with no surface cannot be followed, and one with a surface can" do
    test "every mode the chrome names has a surface, and is a link to it", %{conn: conn} do
      {:ok, live, html} = live(conn, ~p"/everything")

      for {slug, _noun, _glyph, _what, at} <- Chrome.modes() do
        assert at, "#{slug} has no surface"
        assert has_element?(live, ~s|a#mode-#{slug}[href="#{at}"]|)
      end

      refute html =~ "This deployment serves no surface for it."
    end

    # The chrome names a mode and the surface parses that name against §20's own list, so
    # a name only one of them knows is a link that refuses itself when pressed.
    test "every mode the chrome names is one the registry holds" do
      named = for {slug, _n, _g, _w, _at} <- Chrome.modes(), do: slug

      assert Enum.sort(named) == Enum.sort(Surfaces.browse_modes())
    end

    test "every mode with an address is reachable at phone width too", %{conn: conn} do
      # §9.2: nothing is reachable in the rail and not in the tab bar. Four tabs fit
      # across a phone and there are seven modes, so this is what stops a mode gaining a
      # surface and quietly becoming unreachable below the rail's breakpoint.
      with_a_surface = for {slug, _n, _g, _w, at} <- Chrome.modes(), at, do: slug
      {across, more} = Chrome.tabs()

      assert [_, _, _, _] = across

      {:ok, live, _html} = live(conn, ~p"/everything")

      for slug <- with_a_surface do
        assert slug in Enum.map(across ++ more, &elem(&1, 0)),
               "#{slug} has a surface but no tab, so it cannot be reached on a phone"

        assert has_element?(live, ~s|nav[aria-label="Modes"] a#tab-#{slug}|)
      end

      # The rest are behind More, which marks itself current where the mode is one of them.
      assert has_element?(live, "#tab-more summary", "More")

      {:ok, live, _html} = live(conn, ~p"/sets")
      assert has_element?(live, ~s|#tab-more a#tab-sets[aria-current="page"]|)
    end

    # §9.2 makes a mode a way of looking rather than a filter, so Sets shows what gathers
    # others and nothing else — and the count beside it has to be of that, because a
    # count taken against the whole catalogue would promise holdings Sets does not show.
    test "Sets holds what gathers others, and says so", %{conn: conn} do
      release = a_release()
      letter = named("A letter", "document")

      {:ok, _live, html} = live(conn, ~p"/sets")

      assert html =~ ~s|href="/works/#{release}/play"|
      refute html =~ ~s|href="/works/#{letter}|
      assert html =~ "of 1 holding"
    end

    # §9.2 makes People the agents a household's holdings credit, and an agent is a res:
    # pressing one opens the page that is about them rather than a list narrowed by them.
    test "People lists the agents, each at its own address", %{conn: conn} do
      # A credit is written by placement and nowhere else, so this is a placed release
      # rather than rows assembled here: what the mode lists is what ingest recorded.
      MusicFixtures.library!()

      {:ok, _live, html} = live(conn, ~p"/people")

      assert html =~ "Miles Davis"
      assert html =~ ~s|href="/artists/|
    end

    # §9.2: Places is places "as a list and as a map". The list is every place something
    # was made in or within; the map draws the places of capture where the gazetteer the
    # household holds puts them, and says how many it could not.
    test "Places lists every place, and maps the places of capture the gazetteer positions",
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

      # The address is a collection's too, so the page is what a request for HTML reaches.
      {:ok, live, _html} =
        conn |> Plug.Conn.put_req_header("accept", "text/html") |> live(~p"/places")

      assert has_element?(live, "#places-said", "3 places, where 2 of 3 holdings were made")

      for place <- [grand_rapids, michigan, garden] do
        assert has_element?(live, ~s|#places-list-#{place}[href="/places?place=#{place}"]|)
      end

      assert has_element?(live, ~s|#places-map-#{grand_rapids}[cx="-85.66809"][cy="-42.96336"]|)
      refute has_element?(live, "#places-map-#{michigan}")
      refute has_element?(live, "#places-map-#{garden}")

      assert has_element?(
               live,
               "#places-map-caption",
               "Where one of the two places of capture is. One is not drawn: nothing held here says where."
             )

      assert has_element?(live, "#places-none", "1 holding")
      assert render(live) =~ "has no place recorded."

      # A place pressed is the holdings made there.
      live |> element("#places-list-#{grand_rapids}") |> render_click()

      assert render(live) =~ "A photograph"
      refute render(live) =~ "A third"
    end

    # spec-07 §4.1: the address answers every place as the representation where the
    # interface is not asked for, and the mode where it is.
    test "the Places address answers the places themselves where no page is asked for",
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

  # §17.6: a list is gone through by a control that depends on no scrolling, and each entry
  # carries its place in the window and the size of the whole. The window is the address's,
  # so a small one stated there stands in for sixty.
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
      assert has_element?(live, "#position-of-#{second}", "2 of 2 shown, of 5 holdings")

      # A step is sixty, or what is left where fewer are.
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
      assert has_element?(live, "#position-of-#{third}", "3 of 5 shown, of 5 holdings")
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

      assert has_element?(live, "#position-of-#{second}", "2 of 2 shown, of 3 holdings")

      live |> element("#rows-further-next") |> render_click()

      assert_push_event(live, "focus-entry", %{id: id})
      assert id == "tile-#{third}"
    end

    test "the selection's box takes the rows the window shows", %{conn: conn} do
      for n <- 1..3, do: named("Letter #{n}", "document")

      {:ok, live, _html} = live(conn, ~p"/everything?category=document&shown=2")

      assert has_element?(live, ~s|label[for="select-all"]|, "Select the 2 shown")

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

      assert html =~ "ten is not a number of holdings to show."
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
      # §4.4: "the deployment asks before it renders. It does not choose." So an
      # undeclared device gets the question, carrying where it was going.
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

      assert has_element?(live, "#identity-principal", "Ada Lovelace")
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

    # §11.3: a moving image is pictured by a frame of it, not by an image profile it has
    # none of.
    test "a moving image's tile is its key frame", %{conn: conn} do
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

    # A tool that tried and could not is a different fact from one that has not tried, and
    # asking again would only fail again until a person clears the finding.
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

  # Placed and normalized from the inbox, so the holding has bytes a picture can be made
  # from; answered as its work.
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

  # Who raised the pair is immaterial to the door, which counts every pair still open,
  # so this takes a principal of its own rather than the one the proxy vouched for.
  defp an_open_candidate do
    {:ok, principal} = Principals.create_principal(%{role: "member"})

    # A pair names two holdings, so the manifestation each letter is held as.
    [one, other] =
      for name <- ["a letter", "the same letter"] do
        [expression] = name |> named("document") |> Catalog.expressions_of()
        [manifestation] = Catalog.manifestations_of(expression.id)
        manifestation.id
      end

    {:ok, candidate} = Dedup.propose(one, other, principal.id)

    candidate
  end

  # A nil category is what ingest leaves behind for a commentary stream: a work of its
  # own embodied in the film's manifestation, which nothing categorizes.
  # A release is a work whose expression gathers another's, which is the relation §9.2's
  # Sets mode is a way of looking at. The track it gathers is not an entry of its own,
  # which is what makes the mode's selection assertable from one pair.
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

  # Where the gazetteer the household holds says a place is, and the key placing one of
  # the catalogue's places there.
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

  # A work made in Grand Rapids, which is within Michigan.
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
