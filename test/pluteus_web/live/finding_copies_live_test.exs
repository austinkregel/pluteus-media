defmodule PluteusWeb.FindingCopiesLiveTest do
  @moduledoc "One place where files are held more than once, seen and decided."

  use PluteusWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Pluteus.HeldTwiceFixtures

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Dedup.Sets
  alias Pluteus.Lifecycle
  alias Pluteus.Playback
  alias Pluteus.Principals
  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias PluteusWeb.Device

  @days Lifecycle.window_days()
  @profile %Profile{language: nil, assigner_id: nil}

  setup %{conn: conn, actor: actor} do
    subject = a_subject()

    conn =
      conn
      |> signed_in_as(subject)
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn, actor: actor.id, principal: Principals.admit(issuer(), subject).id}
  end

  describe "spec-10 §16.1. A place says what it holds and where it stands" do
    test "its name, that its copies are different things, its files and the bytes repeated",
         %{conn: conn} do
      seasons!("Copper Tides", [1, 2, 6, 7, 8])
      place = only_place!()
      live = opened!(conn, place)

      assert has_element?(live, "#copies-title", "Copper Tides")
      assert has_element?(live, "#copies-different", "Different episodes")
      assert has_element?(live, "#copies-held", "5 files, each held as two episodes")
      assert has_element?(live, "#copies-facts", "Same bytes")
      assert has_element?(live, "#copies-facts", "5.0 kB repeated")
      assert has_element?(live, "#copies-trail-0[href='/findings']", "Findings")
      assert has_element?(live, "#rail-findings-count", "5 to decide")
    end

    test "each file as what each side says it is, with its size, chosen", %{conn: conn} do
      seasons!("Copper Tides", [1, 2])
      place = only_place!()
      live = opened!(conn, place)
      [first, second] = place.rows

      assert has_element?(live, "#copies-rows thead", "Season 1")
      assert has_element?(live, "#copies-rows thead", "Season 3")

      for row <- [first, second], suffix <- ["", "-narrow"] do
        assert has_element?(live, "#set-#{row.id}#{suffix}[checked]")
      end

      assert has_element?(live, "#row-#{first.id}", "First harbour 1")
      assert has_element?(live, "#row-#{first.id}", "Third harbour 1")
      assert has_element?(live, "#row-#{first.id}", "1.0 kB")
      assert has_element?(live, "#row-#{first.id}-narrow", "Third harbour 1")
    end

    test "where it is among the places, with the ones either side", %{conn: conn} do
      [one, two, three] = three_places!()
      live = opened!(conn, two)

      assert has_element?(live, "#copies-steps-said", "2 of 3 places")
      assert has_element?(live, "#copies-steps-previous[href='/findings/copies/#{one.key}']")
      assert has_element?(live, "#copies-steps-next[href='/findings/copies/#{three.key}']")

      live |> element("#copies-steps-next") |> render_click()
      planned!(live)

      assert has_element?(live, "#copies-steps-said", "3 of 3 places")
      assert has_element?(live, "#copies-steps-next[disabled]")
      assert has_element?(live, "#copies-title", hd(three.sides).name)
    end

    test "a file away from its folder is missing", %{conn: conn} do
      series = series!("Copper Tides")

      episode!(series, {1, 1}, "One", "shows/a/S01E01.mkv",
        bytes: "1",
        missing_since: ~U[2026-11-01 00:00:00.000000Z]
      )

      episode!(series, {3, 1}, "Three", "shows/b/S03E01.mkv", bytes: "1")
      place = only_place!()
      live = opened!(conn, place)

      assert has_element?(live, "#copies-missing", "1 missing")
      assert has_element?(live, "#row-#{hd(place.rows).id}", "Missing")
    end
  end

  describe "spec-10 §16.1. Either of what is held can be opened, to tell which is right" do
    test "a film or an episode plays in a window of its own", %{conn: conn} do
      seasons!("Copper Tides", [1])
      place = only_place!()
      live = opened!(conn, place)
      [%{id: id, copies: [%{work_id: work} | _rest]}] = place.rows

      assert has_element?(
               live,
               "#open-#{id}[href='/works/#{work}/play?playing=true'][target=_blank]"
             )
    end

    test "sound plays on this page, which keeps what is selected",
         %{conn: conn, principal: principal} do
      releases!()
      place = only_place!()
      live = opened!(conn, place)
      [one, two] = tracks(place)

      live |> element("#set-#{two.id}") |> render_click()
      live |> element("#open-#{one.id}") |> render_click()

      assert %{} = Playback.current(principal, @profile)
      refute has_element?(live, "#set-#{two.id}[checked]")
      planned!(live)
    end

    test "a browser not enrolled says so", %{conn: conn, principal: principal} do
      releases!()
      place = only_place!()
      {:ok, device} = Principals.device_for_browser(Repo.get!(Principal, principal), nil, "Desk")

      {1, _none} =
        Repo.update_all(
          from(c in DeviceCredential, where: c.device_id == ^device.id),
          set: [revoked_at: DateTime.utc_now(), revoked_by: principal]
        )

      live = conn |> Plug.Test.put_req_cookie(Device.cookie(), device.id) |> opened!(place)
      live |> element("#open-#{hd(tracks(place)).id}") |> render_click()

      assert has_element?(live, "#flash-error", "Not enrolled")
    end

    defp tracks(place),
      do: for(%{copies: [%{category: "music_recording"} | _]} = row <- place.rows, do: row)
  end

  describe "spec-03 §8.3. Deciding a place keeps one side of it, or both" do
    test "nothing is chosen while the sides are different things, and each says what it sends away",
         %{conn: conn} do
      seasons!("Copper Tides", [1, 2, 6, 7, 8])
      place = only_place!()
      live = opened!(conn, place)
      {one, three} = sides(place)

      refute has_element?(live, "#copies-decision input[name=choice][checked]")
      assert has_element?(live, "#copies-decide[disabled]")
      assert has_element?(live, "#copies-decide-why", "Needs a choice")

      assert has_element?(
               live,
               "#keep-#{three}-said",
               "Episodes 1, 2 and 6–8 of Season 1 go to the recycle bin for #{@days} days."
             )

      assert has_element?(live, "#keep-#{one}-said", "of Season 3 go to the recycle bin")
      assert has_element?(live, "label[for=keep-apart]", "Both")
      assert has_element?(live, "#keep-apart-said", "Kept as two episodes · not raised again")
      assert has_element?(live, "#copies-kept", "Both files stay in the library")
    end

    test "keeps the side chosen, against whoever chose it, and opens the next place saying so",
         %{conn: conn, principal: principal} do
      [_one, two, three] = three_places!()
      {one, keep} = sides(two)
      kept = for row <- two.rows, copy <- row.copies, copy.side == keep, do: copy.work_id
      gone = for row <- two.rows, copy <- row.copies, copy.side == one, do: copy.work_id

      live = opened!(conn, two)
      choose(live, keep)
      assert has_element?(live, "#copies-decide", "Keep 2 as #{isolated("Season 3")}")
      decide(live, keep)
      assert_patch(live, "/findings/copies/#{three.key}")

      for work <- kept, do: assert({:live, _} = Lifecycle.state(work))
      for work <- gone, do: assert({:recycled, _, _} = Lifecycle.state(work))

      assert [^principal, ^principal] =
               for(
                 %{decision: :same_manifestation} = c <- Repo.all(Candidate),
                 do: c.decided_by
               )

      said = "#{isolated(hd(two.sides).name)} · 2 episodes kept as #{isolated("Season 3")}"
      assert has_element?(live, "#last-decided", said)
      assert has_element?(live, "#shell-announcement", said)
      assert has_element?(live, "#copies-steps-said", "2 of 2 places")
      refute has_element?(live, "#copies-decision input[name=choice][checked]")
      planned!(live)
    end

    test "the notice leaves with the next step", %{conn: conn} do
      [one, two, _three] = three_places!()
      live = opened!(conn, one)
      decide(live, "apart")
      assert_patch(live, "/findings/copies/#{two.key}")
      assert has_element?(live, "#last-decided")

      live |> element("#copies-skip") |> render_click()
      planned!(live)
      refute has_element?(live, "#last-decided")
    end

    test "both keeps them two, and the last place returns to Findings", %{conn: conn} do
      seasons!("Copper Tides", [1, 2])
      live = opened!(conn, only_place!())
      choose(live, "apart")
      assert has_element?(live, "#copies-decide", "Keep 2 apart")
      decide(live, "apart")

      {"/findings", flash} = assert_redirect(live, 5_000)
      assert flash["info"] == "#{isolated("Copper Tides")} · 2 episodes kept apart"
      assert Enum.map(Repo.all(Candidate), & &1.decision) == [:distinct, :distinct]
    end

    test "only what is selected is decided, and the rest stays to be decided", %{conn: conn} do
      seasons!("Copper Tides", [1, 2, 3])
      place = only_place!()
      {_one, three} = sides(place)
      [first | _others] = place.rows
      live = opened!(conn, place)

      live |> element("#set-#{first.id}") |> render_click()
      planned!(live)

      refute has_element?(live, "#set-#{first.id}[checked]")
      assert has_element?(live, "#copies-decision-card-said", "2 selected")

      assert has_element?(
               live,
               "#keep-#{three}-said",
               "Episodes 2 and 3 of Season 1 go to the recycle bin for #{@days} days."
             )

      choose(live, three)
      decide(live, three)
      settled!(live)

      assert has_element?(live, "#last-decided", "2 episodes kept as #{isolated("Season 3")}")
      assert has_element?(live, "#copies-held", "1 file, held as two episodes")
      assert has_element?(live, "#copies-rows", "First harbour 1")
      assert has_element?(live, "#copies-rows input[checked]")
      refute has_element?(live, "#copies-rows", "First harbour 2")
      planned!(live)
    end

    test "none selected can be decided only after one is", %{conn: conn} do
      seasons!("Copper Tides", [1, 2])
      place = only_place!()
      live = opened!(conn, place)
      choose(live, "apart")
      live |> element("#copies-all") |> render_click()

      refute has_element?(live, "#copies-rows input[checked]")

      assert has_element?(
               live,
               "#copies-decide[disabled][aria-describedby=copies-decision-card-said]"
             )

      assert has_element?(live, "#copies-decision-card-said", "0 selected")

      live |> element("#copies-all") |> render_click()
      planned!(live)
      assert has_element?(live, "#copies-rows input[checked]")
      refute has_element?(live, "#copies-decide[disabled]")
    end

    test "skipping goes to the next, and from the last to Findings", %{conn: conn} do
      [_one, two, three] = three_places!()
      live = opened!(conn, two)
      live |> element("#copies-skip") |> render_click()
      assert_patch(live, "/findings/copies/#{three.key}")
      planned!(live)

      assert {:error, {:live_redirect, %{to: "/findings"}}} =
               live |> element("#copies-skip") |> render_click()
    end
  end

  describe "spec-03 §8.3. The same things in both folders are joined or kept apart" do
    test "joining keeps one name of each", %{conn: conn} do
      folders!(["Tides", "Tides (2014)"])
      place = only_place!()
      live = opened!(conn, place)

      assert has_element?(live, "#copies-title", "Copper Tides, Season 1")
      refute has_element?(live, "#copies-different")
      assert has_element?(live, "#copies-held", "2 files, each held twice")
      assert has_element?(live, "#copies-rows thead", "shows/Tides (2014)")
      refute has_element?(live, "#copies-decision input[name=choice]")
      assert has_element?(live, "#copies-going", "go to the recycle bin for #{@days} days.")
      assert has_element?(live, "#copies-join", "Join 2 episodes")
      assert has_element?(live, "#copies-apart", "Keep apart")

      live |> element("#copies-join") |> render_click()

      {"/findings", flash} = assert_redirect(live, 5_000)
      assert flash["info"] == "#{isolated("Copper Tides, Season 1")} · 2 episodes joined"

      assert Enum.map(Repo.all(Candidate), & &1.decision) ==
               [:same_manifestation, :same_manifestation]
    end

    test "keeping them apart asks no more", %{conn: conn} do
      folders!(["Tides", "Tides (2014)"])
      live = opened!(conn, only_place!())
      live |> element("#copies-apart") |> render_click()

      assert {"/findings", _flash} = assert_redirect(live, 5_000)
      assert Dedup.undecided() == []
    end
  end

  describe "spec-10 §16.1. Sides of every kind are told apart" do
    test "two files an episode in one folder are said by their files", %{conn: conn} do
      series = series!("Copper Tides")

      for number <- 1..2, {name, at} <- [{"Harbour #{number}", "a"}, {"S01E0#{number}", "b"}] do
        place = if at == "a", do: {1, number}

        episode!(series, place, name, "shows/Tides/#{at}-S01E0#{number}.mkv", bytes: "#{number}")
      end

      place = only_place!()
      live = opened!(conn, place)

      assert has_element?(live, "#copies-rows thead", "File 1")
      assert has_element?(live, "#copies-rows thead", "File 2")
      assert has_element?(live, "#row-#{hd(place.rows).id}", "shows/Tides/a-S01E01.mkv")
      assert has_element?(live, "#row-#{hd(place.rows).id}", "shows/Tides/b-S01E01.mkv")
    end

    test "three seasons of one file offer all three", %{conn: conn} do
      seasons!("Copper Tides", [1], [1, 2, 3])
      place = only_place!()
      live = opened!(conn, place)
      [_one, two, _three] = Enum.map(place.sides, & &1.key)

      assert has_element?(live, "#copies-held", "1 file, held as three episodes")
      assert has_element?(live, "label[for=keep-apart]", "All three")
      assert has_element?(live, "#copies-kept", "Every file stays in the library")

      assert has_element?(
               live,
               "#keep-#{two}-said",
               "Episode 1 of Season 1 and episode 1 of Season 3 go to the recycle bin"
             )
    end

    test "four sides are stacked at every width", %{conn: conn} do
      seasons!("Copper Tides", [1], [1, 2, 3, 4])
      place = only_place!()
      live = opened!(conn, place)

      refute has_element?(live, "#copies-rows")
      assert has_element?(live, "#row-#{hd(place.rows).id}-narrow", "Season 4")
    end

    test "whole releases say their tracks and their other files", %{conn: conn} do
      releases!()
      place = only_place!()
      live = opened!(conn, place)
      [_first, second] = place.sides

      assert has_element?(live, "#copies-rows thead", "Salt")
      assert has_element?(live, "#copies-rows thead", "Wire")

      assert has_element?(
               live,
               "#keep-#{second.key}-said",
               ~r/Tracks 1 and 2 and 1 other file of .* go to the recycle bin/
             )
    end

    test "one film under two names is kept by name", %{conn: conn} do
      held!("Lantern Bay", "film", "films/Bay/bay.mkv", bytes: "film")
      held!("Lantern Cove", "film", "films/Cove/cove.mkv", bytes: "film")
      live = opened!(conn, only_place!())

      for name <- ["Lantern Bay", "Lantern Cove"],
          do: assert(has_element?(live, "#copies-decision label", name))

      assert has_element?(live, "#copies-rows thead", "films/Cove")
    end
  end

  describe "spec-10 §16.1. A large place is read a page at a time, and decided whole" do
    test "fifty rows are drawn, and more on asking", %{conn: conn} do
      seasons!("Copper Tides", Enum.to_list(1..52))
      place = only_place!()
      {_one, three} = sides(place)
      live = opened!(conn, place)

      assert drawn(live) == 50
      assert has_element?(live, "#copies-rows-shown", "50 of 52")
      assert has_element?(live, "#copies-decision-card-said", "52 selected")
      refute has_element?(live, "#keep-#{three}-said")

      choose(live, three)
      planned!(live)
      assert has_element?(live, "#keep-#{three}-said", "Episodes 1–52 of Season 1")

      live |> element("#copies-rows-more") |> render_click()
      assert drawn(live) == 52
      assert has_element?(live, "#keep-#{three}[checked]")
    end

    test "a count that is no count is refused", %{conn: conn} do
      seasons!("Copper Tides", [1])
      place = only_place!()

      assert_raise Plug.BadRequestError, fn ->
        live(conn, ~p"/findings/copies/#{place.key}?shown=many")
      end
    end
  end

  describe "spec-03 §8.3. What somebody else did meanwhile is said, and the present state shown" do
    test "one file of several decided elsewhere", %{conn: conn, actor: actor} do
      seasons!("Copper Tides", [1, 2, 3])
      place = only_place!()
      {_one, three} = sides(place)
      [first | _rest] = place.rows
      live = opened!(conn, place)
      choose(live, three)

      {:ok, _outcome} = Sets.decide(place.key, [first.id], :apart, actor)
      :ok = Actor.set("")
      decide(live, three)
      settled!(live)

      assert has_element?(live, "#flash-error", "Not decided · 1 changed meanwhile")
      refute has_element?(live, "#set-#{first.id}")
      assert has_element?(live, "#copies-decision-card-said", "2 selected")
      assert has_element?(live, "#keep-#{three}[checked]")
      assert has_element?(live, "#copies-held", "2 files")
      assert [_, _] = Dedup.undecided()
      planned!(live)
    end

    test "the whole place decided elsewhere returns to Findings", %{conn: conn, actor: actor} do
      seasons!("Copper Tides", [1, 2])
      place = only_place!()
      live = opened!(conn, place)
      choose(live, "apart")

      {:ok, _outcome} = Sets.decide(place.key, Enum.map(place.rows, & &1.id), :apart, actor)
      :ok = Actor.set("")
      decide(live, "apart")

      {"/findings", flash} = assert_redirect(live, 5_000)
      assert flash["error"] == "Already decided"
    end

    test "a decision that ends after another place was opened is said of the place it decided",
         %{conn: conn} do
      [one, two, _three] = three_places!()
      live = opened!(conn, one)
      choose(live, "apart")
      left_while_deciding(live, "apart", ~p"/findings/copies/#{two.key}")
      settled!(live)

      assert has_element?(live, "#last-decided", "#{isolated("Copper Tides")} · 3 episodes")
      assert has_element?(live, "#copies-title", "Salt Roads")
      assert has_element?(live, "#copies-steps-said", "1 of 2 places")
      assert has_element?(live, "#copies-decision-card-said", "2 selected")
      planned!(live)
    end

    test "a refusal that comes after another place was opened names the place refused",
         %{conn: conn, actor: actor} do
      [one, two, _three] = three_places!()
      live = opened!(conn, one)
      choose(live, "apart")

      {:ok, _outcome} = Sets.decide(one.key, [hd(one.rows).id], :apart, actor)
      :ok = Actor.set("")
      left_while_deciding(live, "apart", ~p"/findings/copies/#{two.key}")
      settled!(live)

      assert has_element?(
               live,
               "#flash-error",
               "#{isolated("Copper Tides")} not decided · 1 changed meanwhile"
             )

      refute has_element?(live, "#last-decided")
      assert has_element?(live, "#copies-title", "Salt Roads")
      planned!(live)
    end

    test "a place that is not there returns to Findings", %{conn: conn} do
      :ok = Actor.set("")

      assert {:error, {:live_redirect, %{to: "/findings", flash: flash}}} =
               live(conn, ~p"/findings/copies/gone")

      assert flash["info"] == "No longer held twice"
    end
  end

  describe "spec-03 §8.3. A refusal is said with what refused" do
    test "a cover of two versions cannot be joined, and the choice says why", %{conn: conn} do
      album = album!("Salt")
      one = cover!(album.manifestation, "music/Salt/cover.jpg", bytes: "cover")
      other = cover!(album.manifestation, "music/Salt/front.jpg", bytes: "cover")

      for %{work: work, manifestation: manifestation} <- [one, other] do
        {:ok, %{expression: expression}} = Catalog.add_expression(work, "Again")
        {:ok, _} = Catalog.embody(expression.id, manifestation)
      end

      live = opened!(conn, only_place!())

      assert has_element?(live, "#copies-decision-card", "Several versions in one file")
      assert [_undecided] = Dedup.undecided()
    end

    test "a side this place has not is raised rather than decided", %{conn: conn} do
      seasons!("Copper Tides", [1])
      live = opened!(conn, only_place!())
      Process.flag(:trap_exit, true)

      assert {{%ArgumentError{message: message}, _stack}, _call} =
               catch_exit(render_submit(live, "decide", %{"choice" => "elsewhere"}))

      assert message =~ "not a side"
      assert [_undecided] = Dedup.undecided()
    end
  end

  defp seasons!(name, numbers, seasons \\ [1, 3]) do
    series = series!(name)
    called = %{1 => "First", 2 => "Second", 3 => "Third", 4 => "Fourth"}

    for season <- seasons, number <- numbers do
      episode!(
        series,
        {season, number},
        "#{called[season]} harbour #{number}",
        "shows/#{name}/#{season}/S0#{season}E#{number}.mkv",
        bytes: "#{name} #{number}"
      )
    end
  end

  defp folders!(folders) do
    series = series!("Copper Tides")

    for {folder, index} <- Enum.with_index(folders), number <- 1..2 do
      episode!(
        series,
        if(index == 0, do: {1, number}),
        "Harbour #{number}",
        "shows/#{folder}/S01E0#{number}.mkv",
        bytes: "#{number}"
      )
    end
  end

  defp releases! do
    for name <- ["Salt", "Wire"] do
      album = album!(name)

      for number <- 1..2 do
        track!(album, number, "#{name} #{number}", "music/#{name}/0#{number}.flac",
          bytes: "#{number}"
        )
      end

      cover!(album.manifestation, "music/#{name}/cover.jpg", bytes: "cover")
    end
  end

  defp three_places! do
    for {name, count} <- [{"Copper Tides", 3}, {"Salt Roads", 2}, {"Wire Hill", 1}],
        do: seasons!(name, Enum.to_list(1..count))

    places!()
  end

  defp places! do
    _found = Dedup.detect()
    :ok = Actor.set("")

    for %{key: key} <- Sets.places(@profile).places do
      {:ok, place} = Sets.place(key, @profile)
      place
    end
  end

  defp only_place! do
    [place] = places!()
    place
  end

  defp opened!(conn, place) do
    {:ok, live, _html} = live(conn, ~p"/findings/copies/#{place.key}")
    planned!(live)
    live
  end

  defp planned!(live, left \\ 400) do
    cond do
      not (render(live) =~ "Calculating") ->
        :ok

      left == 0 ->
        flunk("what each side sends away is still being worked out")

      true ->
        Process.sleep(25)
        planned!(live, left - 1)
    end
  end

  defp sides(%{sides: [one, three]}), do: {one.key, three.key}

  defp choose(live, choice),
    do: live |> element("#copies-decision") |> render_change(%{"choice" => choice})

  defp decide(live, choice),
    do: live |> element("#copies-decision") |> render_submit(%{"choice" => choice})

  defp left_while_deciding(live, choice, to) do
    leaving =
      Repo.checkout(fn ->
        decide(live, choice)
        leaving = Task.async(fn -> render_patch(live, to) end)
        reading!(live)
        leaving
      end)

    Task.await(leaving)
  end

  defp reading!(live, left \\ 200)
  defp reading!(_live, 0), do: flunk("the page never began to open the other place")

  defp reading!(live, left) do
    if answers?(live.pid) do
      Process.sleep(10)
      reading!(live, left - 1)
    end
  end

  defp answers?(pid) do
    _state = :sys.get_state(pid, 250)
    true
  catch
    :exit, {:timeout, _call} -> false
  end

  defp settled!(live, left \\ 200) do
    cond do
      not has_element?(live, "#copies[aria-busy=true]") ->
        :ok

      left == 0 ->
        flunk("the decision is still pending")

      true ->
        Process.sleep(25)
        settled!(live, left - 1)
    end
  end

  defp drawn(live) do
    live
    |> render()
    |> LazyHTML.from_document()
    |> LazyHTML.query("#copies-rows tbody tr")
    |> Enum.count()
  end
end
