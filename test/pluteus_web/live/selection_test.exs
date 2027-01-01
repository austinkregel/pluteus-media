defmodule PluteusWeb.SelectionTest do
  @moduledoc "Selecting several holdings and acting on them at once."

  use PluteusWeb.ConnCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  alias Pluteus.Bulk
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo
  alias Pluteus.Sets
  alias Pluteus.StorageFixtures
  alias Pluteus.Workers.VerifyAsset

  setup %{conn: conn} do
    letters =
      for name <- ["Letter to Marie", "Letter in an unrecognised hand", "Ration book"],
          do: letter!(name)

    %{
      conn:
        conn
        |> signed_in_as(a_subject())
        |> on_a_surface()
        |> Plug.Conn.put_req_header("accept", "text/html"),
      letters: letters
    }
  end

  defp letter!(name, category \\ "scan") do
    {:ok, %{work: work, manifestation: edition}} =
      Catalog.create_work(%{nomen_string: name, provenance: :automatic})

    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)
    {:ok, %{digital_item: item}} = Catalog.create_digital_item(edition.id, name)

    {:ok, %{asset: asset}} =
      Catalog.create_asset(
        item.id,
        %{
          location: StorageFixtures.stored!("#{name}.png", StorageFixtures.png(name)),
          essence: :lossless,
          verification_interval_seconds: 90 * 86_400,
          roles: [%{role_class: :acquired, role: "original-scan"}]
        },
        "#{name}.png"
      )

    %{work: work.id, edition: edition.id, asset: asset.id}
  end

  defp opened(conn) do
    :ok = Pluteus.Actor.set("")
    {:ok, live, _html} = live(conn, ~p"/everything?category=scan")
    selecting(live)
  end

  defp selecting(live) do
    live |> element("#select-toggle") |> render_click()
    live
  end

  defp select(live, %{work: work}), do: live |> element("#select-#{work}") |> render_click()

  describe "§15.2. A selection is made from the rows, and the bar says what it holds" do
    test "rows carry no boxes until Select is pressed, and pressing it again clears what was chosen",
         %{conn: conn, letters: [one | _]} do
      :ok = Pluteus.Actor.set("")
      {:ok, live, _html} = live(conn, ~p"/everything?category=scan")

      assert has_element?(live, ~s|#select-toggle[aria-pressed="false"]|, "Select")
      refute has_element?(live, "#select-#{one.work}")
      refute has_element?(live, "#select-all")

      selecting(live)

      assert has_element?(live, ~s|#select-toggle[aria-pressed="true"]|)
      select(live, one)
      assert has_element?(live, "#selection-count", "1 selected")

      selecting(live)

      refute has_element?(live, "#selection")
      refute has_element?(live, "#select-#{one.work}")
    end

    test "no bar until something is selected, then the count and Clear", %{
      conn: conn,
      letters: [one, two, _three]
    } do
      live = opened(conn)

      refute has_element?(live, "#selection")
      assert has_element?(live, "label[for=select-all]", "Select all 3")

      select(live, one)
      select(live, two)

      assert has_element?(live, "#selection-count", "2 selected")
      assert has_element?(live, "#select-#{one.work}[checked]")
      assert has_element?(live, "#selection", "Recorded against")

      live |> element("#selection-clear") |> render_click()

      refute has_element?(live, "#selection")
      refute has_element?(live, "#select-#{one.work}[checked]")
    end

    test "Select all takes every row shown, and again takes them off", %{conn: conn} do
      live = opened(conn)

      live |> element("#select-all") |> render_click()
      assert has_element?(live, "#selection-count", "3 selected")

      live |> element("#select-all") |> render_click()
      refute has_element?(live, "#selection")
    end

    test "each row says what is known of its bytes", %{conn: conn, letters: [one | _]} do
      live = opened(conn)

      assert has_element?(live, "#standing-#{one.work}", "Unverified")
    end
  end

  describe "§15.2. A grid of pictures is selected from as a list is" do
    setup do
      %{photographs: for(name <- ["The pier", "The lighthouse"], do: letter!(name, "photograph"))}
    end

    test "each tile has its own box, beside its link, and the bar counts what is chosen", %{
      conn: conn,
      photographs: [pier, lighthouse]
    } do
      :ok = Pluteus.Actor.set("")
      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph")
      selecting(live)

      assert has_element?(live, "#tile-#{pier.work}")
      assert has_element?(live, "label[for=select-#{pier.work}]", "Select The pier")
      refute has_element?(live, "#tile-#{pier.work} input")
      assert has_element?(live, "label[for=select-all]", "Select all 2")

      select(live, pier)

      assert has_element?(live, "#selection-count", "1 selected")
      assert has_element?(live, "#select-#{pier.work}[checked]")
      assert has_element?(live, "#tile-#{pier.work} span.outline-border-strong")
      refute has_element?(live, "#tile-#{lighthouse.work} span.outline-border-strong")
      assert has_element?(live, "#standing-#{pier.work}", "Unverified")
    end

    test "an action taken from the grid acts on the pictures chosen", %{
      conn: conn,
      photographs: [pier, lighthouse]
    } do
      :ok = Pluteus.Actor.set("")
      {:ok, live, _html} = live(conn, ~p"/everything?category=photograph")
      selecting(live)

      live |> element("#select-all") |> render_click()
      live |> element("#selection-date") |> render_click()
      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1962-08"})

      assert has_element?(live, "#selection-notice", "August 1962 set on two")

      assert Bulk.dates([pier.work, lighthouse.work]) == %{
               pier.work => "1962-08",
               lighthouse.work => "1962-08"
             }
    end
  end

  describe "The same thing… for exactly two" do
    test "is offered for two and not for three", %{conn: conn, letters: [one, two, three]} do
      live = opened(conn)
      select(live, one)
      refute has_element?(live, "#selection-same")

      select(live, two)
      assert has_element?(live, "#selection-same", "Same thing…")

      select(live, three)
      refute has_element?(live, "#selection-same")
    end

    test "raises the pair and opens its card on the findings surface with its levels",
         %{conn: conn, letters: [one, two, _three]} do
      live = opened(conn)
      select(live, one)
      select(live, two)

      live |> element("#selection-same") |> render_click()
      {"/findings/pairs/" <> pair, _flash} = assert_redirect(live)

      assert %Candidate{signal: :member, decision: nil} = Repo.get!(Candidate, pair)

      :ok = Pluteus.Actor.set("")
      {:ok, findings, _html} = live(conn, ~p"/findings/pairs/#{pair}")

      assert has_element?(findings, "#deciding-#{pair}")

      assert has_element?(
               findings,
               "label[for=level-#{pair}-same_work]",
               "The same thing, scanned twice"
             )
    end
  end

  describe "Name the hand" do
    test "is asked in the words of what they are, and names each", %{
      conn: conn,
      letters: [one, two, _]
    } do
      live = opened(conn)
      select(live, one)
      select(live, two)

      live |> element("#selection-maker") |> render_click()
      assert has_element?(live, "#selection-maker[aria-expanded=true]", "Name the hand")
      assert has_element?(live, "#selection-maker-heading", "Hand · 2 scans")
      assert has_element?(live, "#selection-maker-commit[disabled]", "Name the hand on 2")

      live |> element("#selection-maker-panel") |> render_change(%{"find" => "Eleanor Kregel"})

      assert has_element?(
               live,
               "#selection-maker-found",
               "No one named “#{isolated("Eleanor Kregel")}”"
             )

      assert has_element?(
               live,
               "#selection-maker-offer-new-0",
               "Add “#{isolated("Eleanor Kregel")}” as someone new"
             )

      live |> element("#selection-maker-offer-new-0") |> render_click()

      assert has_element?(live, "#selection-maker-chosen", "Eleanor Kregel")

      live |> element("#selection-maker-panel") |> render_submit(%{})

      assert has_element?(
               live,
               "#selection-notice",
               "#{isolated("Eleanor Kregel")} named on two"
             )

      assert Bulk.named([one.work, two.work], :author, %Profile{}) == %{
               one.work => ["Eleanor Kregel"],
               two.work => ["Eleanor Kregel"]
             }
    end

    test "counts the people found and not the offer to add someone new, and the field is described by who is named already",
         %{conn: conn, letters: [one, two, _]} do
      live = opened(conn)
      select(live, one)
      live |> element("#selection-maker") |> render_click()
      live |> element("#selection-maker-panel") |> render_change(%{"find" => "Eleanor Kregel"})
      live |> element("#selection-maker-offer-new-0") |> render_click()
      live |> element("#selection-maker-panel") |> render_submit(%{})

      select(live, two)
      live |> element("#selection-maker") |> render_click()

      assert has_element?(live, "#selection-maker-already", "1 of 2 already named")

      assert has_element?(
               live,
               "#selection-maker-find[aria-describedby='selection-maker-found selection-maker-already']"
             )

      live |> element("#selection-maker-panel") |> render_change(%{"find" => "Eleanor"})

      assert has_element?(live, "#selection-maker-found", "1 person")
      assert has_element?(live, "#selection-maker-offer-new-1", "as someone new")

      assert has_element?(
               live,
               "#selection-maker-find[aria-controls=selection-maker-offers]"
             )

      live |> element("#selection-maker-panel") |> render_change(%{"find" => "Eleanor Kregel"})

      assert has_element?(live, "#selection-maker-found", "1 person")
      refute has_element?(live, "#selection-maker-offer-new-1")
    end

    test "is not offered for holdings of several kinds, and says why", %{
      conn: conn,
      letters: [one | _]
    } do
      {:ok, %{work: film}} =
        Catalog.create_work(%{nomen_string: "The Dig", provenance: :automatic})

      {:ok, _} = Catalog.categorize(film.id, Place.category_scheme(), "document", :automatic)

      :ok = Pluteus.Actor.set("")
      {:ok, live, _html} = live(conn, ~p"/everything?category=scan,document")
      selecting(live)
      live |> element("#select-#{one.work}") |> render_click()
      live |> element("#select-#{film.id}") |> render_click()

      assert has_element?(live, "#selection-maker[disabled]", "Name who made them")
      assert has_element?(live, "#selection-maker-why", "More than one kind selected")
    end
  end

  describe "Set a date" do
    test "dates each, and a date in no form is refused in place", %{
      conn: conn,
      letters: [one, two, _]
    } do
      live = opened(conn)
      select(live, one)
      select(live, two)
      live |> element("#selection-date") |> render_click()

      assert has_element?(live, "#selection-date-heading", "Date made")

      live |> element("#selection-date-panel") |> render_submit(%{"date" => "March 1943"})
      assert has_element?(live, "#selection-date-refused", "Not a date")
      assert Bulk.dates([one.work]) == %{}

      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1943-03"})

      assert has_element?(live, "#selection-notice", "March 1943 set on two")
      assert Bulk.dates([one.work, two.work]) == %{one.work => "1943-03", two.work => "1943-03"}
    end

    test "the dates already held are said in words, and describe the field", %{
      conn: conn,
      letters: [one, two, three]
    } do
      live = opened(conn)
      select(live, one)
      live |> element("#selection-date") |> render_click()

      assert has_element?(live, "#selection-date-field[aria-describedby=selection-date-form]")

      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1943-03-14"})
      live |> element("#selection-clear") |> render_click()
      select(live, two)
      live |> element("#selection-date") |> render_click()
      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1943"})

      select(live, one)
      select(live, three)
      live |> element("#selection-date") |> render_click()

      assert has_element?(
               live,
               "#selection-date-already",
               "2 of 3 already dated: 1943 and 14 March 1943."
             )

      assert has_element?(
               live,
               "#selection-date-field[aria-describedby='selection-date-form selection-date-already']"
             )
    end

    test "Undo beside what was done puts back what each said before", %{
      conn: conn,
      letters: [one, two, _]
    } do
      live = opened(conn)
      select(live, one)
      select(live, two)
      live |> element("#selection-date") |> render_click()
      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1943-03"})

      live |> element("#selection-undo") |> render_click()

      assert has_element?(live, "#selection-notice", "Undone on two")
      refute has_element?(live, "#selection-undo")
      assert Bulk.dates([one.work, two.work]) == %{}
    end

    test "Undo is not offered for what cannot be undone, nor once something else is chosen",
         %{conn: conn, letters: [one, two, _]} do
      live = opened(conn)
      select(live, one)
      live |> element("#selection-verify") |> render_click()

      assert has_element?(live, "#selection-notice", "Checking the files")
      refute has_element?(live, "#selection-undo")

      live |> element("#selection-date") |> render_click()
      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1943"})
      assert has_element?(live, "#selection-undo")
      refute has_element?(live, "#changed-together")

      select(live, two)
      refute has_element?(live, "#selection-undo")
      assert has_element?(live, "#changed-together li", "Set the date 1943 on one")
    end

    test "what was changed together here is offered to be undone when the page is opened again",
         %{conn: conn, letters: [one, two, _]} do
      live = opened(conn)
      select(live, one)
      select(live, two)
      live |> element("#selection-date") |> render_click()
      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1943-03"})

      [%{id: change}] = Bulk.made_at("/everything?category=scan", 5)
      again = opened(conn)

      assert has_element?(again, "#changed-#{change}", "Set the date March 1943 on two")

      assert has_element?(
               again,
               "#changed-#{change}",
               "by you, #{Calendar.strftime(DateTime.utc_now(), "%-d %B %Y")}"
             )

      again |> element("#changed-#{change}-undo") |> render_click()

      assert has_element?(again, "#selection-notice", "Undone on two")
      refute has_element?(again, "#changed-together")
      assert Bulk.dates([one.work, two.work]) == %{}
    end

    test "a change that took them off a narrowed list is offered on that list, and Undo brings them back",
         %{conn: conn, letters: [one, two, three]} do
      live = opened(conn)
      live |> element("#select-all") |> render_click()
      live |> element("#selection-date") |> render_click()
      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1943"})

      :ok = Pluteus.Actor.set("")
      {:ok, narrowed, _html} = live(conn, ~p"/everything?category=scan&year=1943")
      selecting(narrowed)
      select(narrowed, one)
      select(narrowed, two)
      narrowed |> element("#selection-date") |> render_click()
      narrowed |> element("#selection-date-panel") |> render_submit(%{"date" => "1950"})

      :ok = Pluteus.Actor.set("")
      {:ok, again, _html} = live(conn, ~p"/everything?category=scan&year=1943")

      refute has_element?(again, "#row-#{one.work}")
      refute has_element?(again, "#row-#{two.work}")
      assert has_element?(again, "#row-#{three.work}")
      assert has_element?(again, "#changed-together li", "Set the date 1950 on two")
      refute has_element?(again, "#changed-together li", "Set the date 1943")

      again |> element("#changed-together button") |> render_click()

      assert has_element?(again, "#selection-notice", "Undone on two")
      assert has_element?(again, "#row-#{one.work}")
      assert has_element?(again, "#row-#{two.work}")
      assert Bulk.dates([one.work, two.work]) == %{one.work => "1943", two.work => "1943"}
    end

    test "one changed since is said by name, and is not offered to be undone", %{
      conn: conn,
      letters: [one, two, _]
    } do
      live = opened(conn)
      select(live, one)
      select(live, two)
      live |> element("#selection-date") |> render_click()
      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1943-03"})
      [%{id: change}] = Bulk.made_at("/everything?category=scan", 5)

      live |> element("#selection-clear") |> render_click()
      select(live, two)
      live |> element("#selection-date") |> render_click()
      live |> element("#selection-date-panel") |> render_submit(%{"date" => "1950"})

      assert has_element?(
               live,
               "#changed-#{change}-why",
               "#{isolated("Letter in an unrecognised hand")} was changed since"
             )

      refute has_element?(live, "#changed-#{change}-undo")
    end
  end

  describe "spec-10 §8.1. Add to a set" do
    test "makes a set of them, then adds another at its end", %{
      conn: conn,
      letters: [one, two, three]
    } do
      live = opened(conn)
      select(live, one)
      select(live, two)
      live |> element("#selection-set") |> render_click()

      live |> element("#selection-set-panel") |> render_change(%{"set" => "new"})

      assert has_element?(live, "#selection-set-new-row #selection-set-name")

      live
      |> element("#selection-set-panel")
      |> render_change(%{"set" => "new", "name" => "Eleanor's wartime letters"})

      assert has_element?(live, "#selection-set-commit", "Make the set and add 2")

      live |> element("#selection-set-panel") |> render_submit(%{})

      assert has_element?(
               live,
               "#selection-notice",
               "#{isolated("Eleanor's wartime letters")} made · two in it"
             )

      [%{id: set, members: [first, second]}] = Sets.all(%Profile{})
      assert [first, second] == [one.work, two.work]
      set_name = isolated("Eleanor's wartime letters")
      assert has_element?(live, "#row-#{one.work}", "1 of 2 in #{set_name}")
      assert has_element?(live, "#row-#{two.work}", "2 of 2 in #{set_name}")
      refute has_element?(live, "#row-#{three.work}", "Eleanor's wartime letters")
      assert has_element?(live, "#selection-count", "2 selected")

      select(live, three)
      live |> element("#selection-set") |> render_click()
      live |> element("#selection-set-panel") |> render_change(%{"set" => set})

      assert has_element?(
               live,
               "#selection-set-#{set}-said",
               "2 in it · #{isolated("Letter to Marie")} and " <>
                 "#{isolated("Letter in an unrecognised hand")} already in it · " <>
                 "1 added at the end"
             )

      assert has_element?(live, "#selection-set-commit", "Add 1 to #{set_name}")

      live |> element("#selection-set-panel") |> render_submit(%{})

      assert has_element?(
               live,
               "#selection-notice",
               "One added to #{set_name} · two already in it"
             )

      assert [%{members: members}] = Sets.all(%Profile{})
      assert members == [one.work, two.work, three.work]
      assert has_element?(live, "#row-#{one.work}", "1 of 3 in #{set_name}")
      assert has_element?(live, "#row-#{three.work}", "3 of 3 in #{set_name}")
    end

    test "adds several to a set's end in the order the rows are listed", %{
      conn: conn,
      letters: [one, two, three]
    } do
      live = opened(conn)
      select(live, one)
      live |> element("#selection-set") |> render_click()

      live
      |> element("#selection-set-panel")
      |> render_change(%{"set" => "new", "name" => "Ration papers"})

      live |> element("#selection-set-panel") |> render_submit(%{})
      [%{id: set}] = Sets.all(%Profile{})

      live |> element("#selection-clear") |> render_click()
      select(live, three)
      select(live, two)
      live |> element("#selection-set") |> render_click()
      live |> element("#selection-set-panel") |> render_change(%{"set" => set})

      assert has_element?(
               live,
               "#selection-set-#{set}-said",
               "1 in it · 2 added at the end"
             )

      listed = live |> render() |> listed_order([two.work, three.work])
      live |> element("#selection-set-panel") |> render_submit(%{})

      assert [%{members: members}] = Sets.all(%Profile{})
      assert members == [one.work | listed]
    end
  end

  defp drawing(name) do
    rendered = render_component(&PluteusWeb.Icon.icon/1, name: name)
    [_whole, path] = Regex.run(~r/ d="([^"]+)"/, rendered)

    path
  end

  defp listed_order(html, works) do
    Enum.sort_by(works, fn work ->
      {at, _length} = :binary.match(html, ~s(id="row-#{work}"))
      at
    end)
  end

  describe "Verify now" do
    test "queues each file's check, and the rows say they are being checked", %{
      conn: conn,
      letters: [one, two, _]
    } do
      live = opened(conn)
      select(live, one)
      select(live, two)

      live |> element("#selection-verify") |> render_click()

      assert_enqueued(worker: VerifyAsset, args: %{asset_id: one.asset})
      assert has_element?(live, "#selection-notice", "Checking the files of two holdings")
      assert has_element?(live, "#standing-#{one.work}", "Checking")
      assert has_element?(live, "#standing-#{two.work}", "Checking")

      notice = live |> element("#selection-notice") |> render()
      assert notice =~ drawing("hero-arrow-path-mini")
      refute notice =~ drawing("hero-information-circle-mini")
    end

    test "a row says what its check found when it finishes", %{conn: conn, letters: [one | _]} do
      live = opened(conn)
      select(live, one)
      live |> element("#selection-verify") |> render_click()

      :ok = perform_job(VerifyAsset, %{asset_id: one.asset})
      _ = :sys.get_state(live.pid)

      assert has_element?(live, "#standing-#{one.work}", "Verified")
    end
  end
end
