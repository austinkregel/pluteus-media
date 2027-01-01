defmodule PluteusWeb.FindingsLiveTest do
  @moduledoc "The findings surface: what is open, set aside and cleared, and the files checks found."

  use PluteusWeb.ConnCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Ecto.Query, only: [from: 2]
  import Pluteus.FindingFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Findings
  alias Pluteus.HeldTwiceFixtures
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.SayKind
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.StorageFixtures
  alias Pluteus.StorageServices
  alias Pluteus.Workers.VerifyAsset
  alias PluteusWeb.Findings.Groups

  @anyone %Profile{}

  setup %{conn: conn} do
    _system = Principals.system!()

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn}
  end

  describe "§16.1. What is open reaches a person" do
    test "each section counts its findings and names its kinds, with their largest group",
         %{conn: conn} do
      for path <- ["a/one.cbz", "b/two.cbz"],
          do: found!("archive_unreadable", lying!("comics", path), %{"format" => "x-fmt/263"})

      found!("archive_unreadable", lying!("books", "c/three.rar"), %{"format" => "fmt/411"})
      recorded!("text_is_not_utf8")

      {:ok, live, _html} = opened(conn)

      assert has_element?(live, "#findings-open", "4 open")
      assert has_element?(live, "#findings-not_taken_in", "3")
      assert has_element?(live, "#findings-kind-archive_unreadable", ~r/ZIP files\s+·\s+2/)

      assert has_element?(
               live,
               "#findings-kind-archive_unreadable-link[href='/findings/kinds/archive_unreadable']"
             )

      assert has_element?(live, "#findings-not_made #findings-kind-text_is_not_utf8-link")
      refute has_element?(live, "#findings", "text_is_not_utf8")
      refute has_element?(live, "#findings-not_linked")
    end

    test "a damaged recording's row goes to the page of damaged recordings", %{conn: conn} do
      found!("recording_cut_short", lying!("music", "An Artist/An Album/01.mp3"), %{}, :play)

      {:ok, live, _html} = opened(conn)

      assert has_element?(
               live,
               "#findings-kind-recording_cut_short-link[href='/findings/recordings']"
             )
    end

    test "what was joined is listed by what the two are, and Mark all seen clears every report",
         %{conn: conn} do
      for scheme <- ["isrc", "openlibrary_work"], do: equated!(scheme)

      {:ok, live, _html} = opened(conn)

      for %{key: key, name: name} <- Findings.groups("equated", @anyone) do
        assert has_element?(
                 live,
                 "#findings-kind-equated-#{key}-link[href='/findings/kinds/equated?group=#{key}']",
                 name
               )
      end

      live |> element("#findings-joined_as_one-all", "Mark all seen") |> render_click()

      assert has_element?(live, "#last-decided", "2 seen")
      refute has_element?(live, "#findings-joined_as_one")
      assert %{open: 0, cleared: 2} = Findings.counts()
      assert cleared_by_person?()
    end

    test "Try all again clears everything not made, and nothing else", %{conn: conn} do
      recorded!("text_is_not_utf8")
      recorded!("text_not_found")
      found!("position_taken", lying!("music", "An Artist/01.flac"), %{}, :place)

      {:ok, live, _html} = opened(conn)
      live |> element("#findings-not_made-all", "Try all again") |> render_click()

      assert has_element?(live, "#last-decided", "2 to be tried again")
      assert ["position_taken"] = for(f <- Ingest.open_findings(), do: f.kind)
      assert cleared_by_person?()
    end

    test "with nothing found the page says what is so", %{conn: conn} do
      {:ok, live, _html} = opened(conn)

      assert has_element?(live, "#findings-to-decide", "Nothing to decide")
      assert has_element?(live, "#findings-open", "Nothing open")
      assert has_element?(live, "#findings-checked", "No files checked")
      refute has_element?(live, "#findings-largest")
      refute has_element?(live, "#findings-decide")
    end
  end

  describe "the largest groups" do
    test "one cause under two kinds is two groups", %{conn: conn} do
      file = lying!("music", "An Artist/01.flac")
      for kind <- ["position_taken", "position_unreadable"], do: found!(kind, file)

      {:ok, live, _html} = opened(conn)

      for kind <- ["position_taken", "position_unreadable"] do
        [%{key: key}] = Findings.groups(kind, @anyone)
        assert has_element?(live, "#findings-group-#{kind}-#{key}", "An Artist")
      end
    end

    test "a group is set aside from its row, as the person's", %{conn: conn} do
      for number <- 1..2,
          do: found!("position_taken", lying!("music", "An Artist/#{number}.flac"))

      {:ok, live, _html} = opened(conn)
      row = "#findings-group-position_taken-#{key!("position_taken")}"

      assert has_element?(live, row, "An Artist")
      live |> element("#{row}-act", "Set aside") |> render_click()

      assert has_element?(live, "#last-decided", "2 set aside")
      assert has_element?(live, "#last-decided-open[href='/findings/set-aside']")
      refute has_element?(live, row)
      assert has_element?(live, "#findings-tab-set-aside", "2")

      refute Repo.all(from f in Finding, select: f.set_aside_by)
             |> Enum.any?(&(&1 in [nil, Principals.system!().id]))
    end

    test "a group decided meanwhile says so and the page shows what is left", %{conn: conn} do
      found!("position_taken", lying!("music", "An Artist/01.flac"))
      member = a_member!()

      {:ok, live, _html} = opened(conn)
      key = key!("position_taken")
      1 = Findings.set_aside({:group, "position_taken", key}, member)

      live |> element("#findings-group-position_taken-#{key}-act") |> render_click()

      assert has_element?(live, "#flash-error", "Already decided")
      refute has_element?(live, "#findings-group-position_taken-#{key}")
      assert [%{set_aside_by: ^member}] = Repo.all(Finding)
    end

    test "sound in a library filed for books is added from the kind's page, never from its row",
         %{conn: conn} do
      sound!("books", "An Author/A Reading/01.mp3")

      {:ok, live, _html} = opened(conn)
      key = key!("category_undecided")

      assert has_element?(
               live,
               "#findings-group-category_undecided-#{key}-open" <>
                 "[href='/findings/kinds/category_undecided?group=#{key}&say=audiobook']",
               "Add as audiobooks"
             )

      assert SayKind.runs(5) == []
    end

    test "each cause is offered with its one action" do
      placed!("books", "An Author/A Novel.epub", "ebook")
      picture!("books", "An Author/A Novel.jpg")
      picture!("books", "Loose/envelope.jpg")
      sound!("music", "An Artist/01.mp3")
      episode!("Pinwheel", 1)
      recorded!("text_is_not_utf8")

      offered =
        for kind <- ~w(category_undecided numbered_only_by_file_name text_is_not_utf8),
            group <- Findings.groups(kind, @anyone),
            into: %{},
            do: {{kind, group.cause}, group |> Groups.offered() |> offered_said()}

      assert %{
               {"category_undecided", :picture_of_a_book} => "Add as covers",
               {"category_undecided", :picture_of_no_book} => "Choose a kind",
               {"category_undecided", :format} => "Choose a kind",
               {"numbered_only_by_file_name", :series} => "Number episodes"
             } = offered

      assert [{{"text_is_not_utf8", _cause}, "Try again"}] =
               Enum.filter(offered, &match?({{"text_is_not_utf8", _}, _}, &1))
    end
  end

  describe "what waits for a decision" do
    test "a place names its sides, counts its files and goes to its page", %{conn: conn} do
      series = HeldTwiceFixtures.series!("Copper Tides")

      for number <- 1..2, season <- [1, 3] do
        HeldTwiceFixtures.episode!(
          series,
          {season, number},
          "Harbour #{season} #{number}",
          "shows/Copper Tides/Season #{season}/E0#{number}.mkv",
          bytes: "tides #{number}"
        )
      end

      Dedup.detect()
      {:ok, live, _html} = opened(conn)
      %{places: [%{key: key}]} = Dedup.Sets.places(@anyone)

      assert has_element?(live, "#findings-to-decide", "2 to decide")

      assert has_element?(
               live,
               "#findings-place-#{key}-link[href='/findings/copies/#{key}']",
               "Copper Tides"
             )

      assert has_element?(live, "#findings-place-#{key}", "Season 1 and Season 3")
      assert has_element?(live, "#findings-place-#{key}", "Different episodes")
      assert has_element?(live, "#findings-places-shown", "1 of 1 place")
      refute has_element?(live, "#findings-pairs")
    end

    test "how many copies each file of a place has is said where it holds several",
         %{conn: conn} do
      for {name, files} <- [{"Copper Tides", 1}, {"Lantern Bay", 2}] do
        series = HeldTwiceFixtures.series!(name)

        for file <- 1..files, copy <- 1..2 do
          HeldTwiceFixtures.episode!(
            series,
            {1, file * 10 + copy},
            "Harbour #{file} #{copy}",
            "shows/#{name}/E#{file}-#{copy}.mkv",
            bytes: "#{name} #{file}"
          )
        end
      end

      Dedup.detect()
      {:ok, live, _html} = opened(conn)
      %{places: places} = Dedup.Sets.places(@anyone)
      %{"Copper Tides" => one, "Lantern Bay" => several} = Map.new(places, &{&1.name, &1})

      assert has_element?(live, "#findings-place-#{one.key}", "Season 1")
      refute has_element?(live, "#findings-place-#{one.key}", "copies each")
      assert has_element?(live, "#findings-place-#{several.key}", "Season 1 · 2 copies each")
    end

    test "the pairs are counted and open on the first, and the old address of one reaches it",
         %{conn: conn} do
      {:ok, pair} = Dedup.propose(song!("Iron Fist"), song!("Iron Fist (live)"), a_member!())

      {:ok, live, _html} = opened(conn)

      assert has_element?(live, "#findings-to-decide", "1 to decide")
      assert has_element?(live, "#rail-findings-count", "1 to decide")
      assert has_element?(live, "#findings-pairs[href='/findings/pairs/#{pair.id}']", "1 pair")

      assert {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/findings?#{[pair: pair.id]}")
      assert to == "/findings/pairs/#{pair.id}"
    end
  end

  describe "a title, file or folder is found" do
    test "among what is open, at an address of its own", %{conn: conn} do
      wanted = found!("position_taken", lying!("music", "Copper Tides/01.flac"))
      other = found!("position_taken", lying!("music", "Lantern Bay/01.flac"))

      {:ok, live, _html} = opened(conn)
      live |> form("#findings-find", %{"find" => " copper "}) |> render_change()

      assert_patch(live, "/findings?find=copper")
      assert has_element?(live, "#findings-results", "1 finding")
      assert has_element?(live, "#shell-announcement", "1 finding")

      assert has_element?(
               live,
               "#finding-#{wanted.id}-link" <>
                 "[href='/findings/kinds/position_taken?finding=#{wanted.id}']",
               "01.flac"
             )

      assert has_element?(live, "#finding-#{wanted.id}", "music/Copper Tides")
      refute has_element?(live, "#finding-#{other.id}")
      refute has_element?(live, "#findings-largest")
    end

    test "says none where nothing is, and a pattern's characters are only characters",
         %{conn: conn} do
      found!("position_taken", lying!("music", "Copper Tides/01.flac"))

      {:ok, live, _html} = opened(conn, ~p"/findings?#{[find: "%"]}")

      assert has_element?(live, "#findings-none", "None")
      assert has_element?(live, "#findings-results", "0 findings")
    end

    test "among what is set aside only, where that is the list", %{conn: conn} do
      open = found!("position_taken", lying!("music", "Copper Tides/01.flac"))
      aside = found!("position_taken", lying!("music", "Copper Tides/02.flac"))
      1 = Findings.set_aside({:findings, [aside.id]}, a_member!())

      {:ok, live, _html} = opened(conn, ~p"/findings/set-aside?#{[find: "copper"]}")

      assert has_element?(live, "#finding-#{aside.id}")
      refute has_element?(live, "#finding-#{open.id}")
      assert has_element?(live, "#findings-tab-set-aside[aria-current=page]")
    end
  end

  describe "what is set aside" do
    test "is listed by group, with who and when, and reopened", %{conn: conn} do
      for number <- 1..2,
          do: found!("position_taken", lying!("music", "An Artist/#{number}.flac"))

      key = key!("position_taken")
      2 = Findings.set_aside({:group, "position_taken", key}, a_member!("Ada Lovelace"))

      {:ok, live, _html} = opened(conn, ~p"/findings/set-aside")
      [%{set_aside_at: at}] = Findings.groups_set_aside(@anyone)
      row = aside_row(key, at)

      assert has_element?(live, row, "An Artist")
      assert has_element?(live, row, "By #{isolated("Ada Lovelace")}")
      assert has_element?(live, row, ~r/When \S/)

      live |> element("#{row}-reopen") |> render_click()

      assert has_element?(live, "#last-decided", "2 reopened")
      refute has_element?(live, "#last-decided-open")
      assert has_element?(live, "#findings-none", "None")
      assert %{open: 2, set_aside: 0} = Findings.counts()
    end

    test "only what one person set aside at one time is reopened with it", %{conn: conn} do
      [one, other] =
        for number <- 1..2,
            do: found!("position_taken", lying!("music", "An Artist/#{number}.flac"))

      member = a_member!()
      earlier = ~U[2026-11-01 10:00:00.000000Z]
      later = ~U[2026-11-02 10:00:00.000000Z]
      1 = Findings.set_aside({:findings, [one.id]}, member, now: earlier)
      1 = Findings.set_aside({:findings, [other.id]}, member, now: later)

      {:ok, live, _html} = opened(conn, ~p"/findings/set-aside")
      [%{key: key}, _earlier] = Findings.groups_set_aside(@anyone)
      live |> element("#{aside_row(key, earlier)}-reopen") |> render_click()

      assert Repo.reload!(one).set_aside_at == nil
      assert Repo.reload!(other).set_aside_at
    end

    test "what was reopened meanwhile says so", %{conn: conn} do
      one = found!("position_taken", lying!("music", "An Artist/01.flac"))
      member = a_member!()
      1 = Findings.set_aside({:findings, [one.id]}, member)
      [%{key: key, set_aside_at: at}] = Findings.groups_set_aside(@anyone)

      {:ok, live, _html} = opened(conn, ~p"/findings/set-aside")
      assert has_element?(live, "#{aside_row(key, at)}-reopen")
      1 = Findings.reopen({:findings, [one.id]}, member)

      render_click(live, "reopen", %{
        "kind" => "position_taken",
        "group" => key,
        "at" => DateTime.to_iso8601(at)
      })

      assert has_element?(live, "#flash-error", "Already reopened")
      assert has_element?(live, "#findings-none", "None")
    end
  end

  describe "what is cleared" do
    test "is listed latest first, a page at a time", %{conn: conn} do
      member = a_member!("Ada Lovelace")

      findings =
        for number <- 1..52 do
          found = found!("position_taken", lying!("music", "An Artist/#{number}.flac"))
          at = DateTime.add(~U[2026-11-01 10:00:00.000000Z], number, :minute)
          1 = Findings.try_again({:findings, [found.id]}, member, now: at)
          found
        end

      {:ok, live, _html} = opened(conn, ~p"/findings/cleared")
      [earliest | _later] = findings
      latest = List.last(findings)

      for said <- [~r/Kind \S/, "By #{isolated("Ada Lovelace")}", ~r/When \S/],
          do: assert(has_element?(live, "#finding-#{latest.id}", said))

      refute has_element?(live, "#finding-#{earliest.id}")
      assert has_element?(live, "#findings-cleared-list-shown", "50 of 52")

      live |> element("#findings-cleared-list-more") |> render_click()

      assert has_element?(live, "#finding-#{earliest.id}")
      refute has_element?(live, "#findings-cleared-list-more")
    end

    test "says none where nothing is", %{conn: conn} do
      {:ok, live, _html} = opened(conn, ~p"/findings/cleared")

      assert has_element?(live, "#findings-none", "None")
      assert has_element?(live, "#findings-tab-cleared[aria-current=page]", "0")
    end
  end

  describe "spec-03 §5.3. Files not checked within their interval" do
    test "the card says how many, since when, and which holdings, and the page counts them",
         %{conn: conn} do
      never = "A letter never checked" |> held!() |> arrived_ago!(95)
      lapsed = held!("A letter checked long ago")
      recent = held!("A letter checked a while ago")
      now = DateTime.utc_now()

      {:ok, _} = Assets.record_verification(lapsed.asset, :verified, days_ago(now, 131))
      {:ok, _} = Assets.record_verification(recent.asset, :verified, days_ago(now, 100))

      {:ok, live, _html} = opened(conn)

      assert has_element?(live, "#findings-overdue", "3 checks overdue")
      assert has_element?(live, "#unverified", "Checks overdue")
      assert has_element?(live, "#unverified-happened", "Oldest overdue 41 days")
      refute has_element?(live, "#unverified", "damaged")

      for %{work: work, asset: asset, name: name} <- [never, lapsed, recent] do
        assert has_element?(
                 live,
                 ~s|#unverified-file-#{asset} a[href^="/works/#{work}"]|,
                 name
               )
      end

      assert has_element?(live, "#verify-now", "Check now")
    end

    test "past the first five the rest are shown when asked for", %{conn: conn} do
      [latest | _earlier] =
        for number <- 1..6, do: "Letter #{number}" |> held!() |> arrived_ago!(95 + number)

      {:ok, live, _html} = opened(conn)

      assert has_element?(live, "#unverified-shown", "5 of 6")
      refute has_element?(live, "#unverified-file-#{latest.asset}")
      live |> element("#unverified-more") |> render_click()
      refute has_element?(live, "#unverified-more")
      assert has_element?(live, "#unverified-file-#{latest.asset}")
    end

    test "a file that arrived within its interval and waits for its first check is not on it",
         %{conn: conn} do
      held!("A letter that arrived today")

      {:ok, live, _html} = opened(conn)

      refute has_element?(live, "#unverified")
      refute has_element?(live, "#findings-overdue")
    end

    test "Check now queues a check of each, and a file found intact leaves the card",
         %{conn: conn} do
      one = "A letter" |> held!() |> arrived_ago!(95)
      other = "Another letter" |> held!() |> arrived_ago!(95)

      {:ok, live, _html} = opened(conn)

      live |> element("#verify-now") |> render_click()
      render_async(live)

      assert_enqueued(worker: VerifyAsset, args: %{asset_id: one.asset})
      assert_enqueued(worker: VerifyAsset, args: %{asset_id: other.asset})
      assert has_element?(live, "#shell-announcement", "Checking 2 files")
      assert has_element?(live, "#unverified-checking", "Checking all 2")
      refute has_element?(live, "#verify-now")

      :ok = perform_job(VerifyAsset, %{asset_id: one.asset})
      reread!(live)

      assert has_element?(live, "#unverified-happened", "Oldest overdue 5 days")
      refute has_element?(live, "#unverified-file-#{one.asset}")
      assert has_element?(live, "#unverified-file-#{other.asset}")

      :ok = perform_job(VerifyAsset, %{asset_id: other.asset})
      reread!(live)

      refute has_element?(live, "#unverified")
      assert has_element?(live, "#findings-checked", "2 files checked · none changed")
    end

    test "a file whose check found it damaged is not said to be merely unchecked",
         %{conn: conn} do
      damaged = "A damaged letter" |> held!() |> arrived_ago!(95)
      {:ok, _} = Assets.record_verification(damaged.asset, :mismatched)

      {:ok, live, _html} = opened(conn)

      refute has_element?(live, "#unverified")
    end

    test "a file checked within its interval is not on the card", %{conn: conn} do
      checked = "A letter" |> held!() |> arrived_ago!(95)
      {:ok, _} = Assets.record_verification(checked.asset, :verified)

      {:ok, live, _html} = opened(conn)

      refute has_element?(live, "#unverified")
      assert has_element?(live, "#findings-checked", "1 file checked · none changed")
    end
  end

  describe "spec-03 §5.4. Files a check found damaged" do
    test "a file whose bytes changed is listed with its holding and where it is kept",
         %{conn: conn} do
      changed = held!("A changed letter")
      {:ok, _} = Assets.record_verification(changed.asset, :mismatched)
      location = Repo.get!(Catalog.Asset, changed.asset).location

      {:ok, live, _html} = opened(conn)

      assert has_element?(live, "#findings-damaged", "1 file damaged")
      assert has_element?(live, "#damaged-mismatched-title", "Changed since it arrived")
      refute has_element?(live, "#damaged-mismatched-happened")
      refute has_element?(live, "#damaged-file-#{changed.asset}-reason")

      assert has_element?(
               live,
               ~s|#damaged-file-#{changed.asset} a[href^="/works/#{changed.work}"]|,
               "A changed letter"
             )

      assert has_element?(live, "#damaged-file-#{changed.asset} bdi", "storage/#{location}")
      assert has_element?(live, "#damaged-mismatched-remedy", "Restore from backup")

      assert has_element?(live, "#rail-findings-count", "1 damaged")
      refute has_element?(live, "#unverified")
    end

    test "a file says when it was last intact, or that it never was", %{conn: conn} do
      intact = held!("A letter once intact")
      never = held!("A letter never intact")

      {:ok, _} =
        Assets.record_verification(intact.asset, :verified, ~U[2026-03-04 10:00:00.000000Z])

      for %{asset: asset} <- [intact, never],
          do: {:ok, _} = Assets.record_verification(asset, :mismatched)

      {:ok, live, _html} = opened(conn)

      refute has_element?(live, "#damaged-file-#{intact.asset}", "Never")
      assert has_element?(live, "#damaged-file-#{never.asset}", ~r/Last intact\s+Never/)
    end

    test "a file that could not be read is a card of its own, with the file error that stopped the read",
         %{conn: conn} do
      gone = held!("A letter whose file is gone")
      location = Repo.get!(Catalog.Asset, gone.asset).location
      :ok = Pluteus.Storage.delete(location)
      {:ok, _} = Assets.verify(gone.asset)

      {:ok, live, _html} = opened(conn)

      assert has_element?(live, "#damaged-unreadable-title", "Could not be read")
      assert has_element?(live, "#damaged-file-#{gone.asset}-reason dt", "Error")

      assert has_element?(
               live,
               "#damaged-file-#{gone.asset}-reason dd",
               "no such file or directory"
             )

      refute has_element?(live, "#damaged-unreadable", "enoent")

      assert has_element?(
               live,
               "#damaged-unreadable-remedy",
               "Needs its storage reachable, or its backup"
             )

      refute has_element?(live, "#damaged-mismatched")
    end

    test "a library file whose bytes changed is a card of its own, saying it may be rewritten",
         %{conn: conn} do
      owned = held!("A changed letter")
      songs = for name <- ["A retagged song", "Another retagged song"], do: held!(name)

      for {song, number} <- Enum.with_index(songs, 1),
          do: in_library!(song, "music:An Artist/An Album/0#{number}.flac")

      for %{asset: asset} <- [owned | songs],
          do: {:ok, _} = Assets.record_verification(asset, :mismatched)

      {:ok, live, _html} = opened(conn)
      [song, other] = songs

      assert has_element?(live, "#damaged-mismatched #damaged-file-#{owned.asset}")
      refute has_element?(live, "#damaged-mismatched #damaged-file-#{song.asset}")
      assert has_element?(live, "#damaged-rewritten #damaged-file-#{song.asset}")

      assert has_element?(live, "#damaged-rewritten-title", "Changed in the library's folders")

      assert has_element?(
               live,
               "#damaged-rewritten-happened",
               "Size and modification time unchanged"
             )

      assert has_element?(
               live,
               "#damaged-rewritten-remedy",
               "Needs its backup, or a new modification time if rewritten on purpose"
             )

      assert has_element?(
               live,
               "#damaged-file-#{song.asset} bdi",
               "music/An Artist/An Album/01.flac"
             )

      refute has_element?(live, "#damaged-file-#{song.asset}", "library:music:")
      refute has_element?(live, "#check-again-mismatched")

      live |> element("#check-again-rewritten", "Check all 2 again") |> render_click()
      render_async(live)

      for %{asset: asset} <- [song, other],
          do: assert_enqueued(worker: VerifyAsset, args: %{asset_id: asset})

      refute_enqueued(worker: VerifyAsset, args: %{asset_id: owned.asset})
    end

    test "a check of a library file with no storage service connected says it waits for one",
         %{conn: conn} do
      song = held!("A song")
      in_library!(song, "library:An Artist/01.flac")

      {:ok, _} = Assets.record_verification(song.asset, :mismatched)
      :ok = StorageServices.ask(song.asset)

      {:ok, live, _html} = live(conn, ~p"/findings")
      said = "#damaged-rewritten-checking"
      assert has_element?(live, said, "Checking · 1 waiting for a storage service")

      an_approved_service!(["library"])
      {:ok, live, _html} = live(conn, ~p"/findings")
      assert has_element?(live, said, "Checking")
      refute has_element?(live, said, "waiting")
    end

    test "Check again asks for a check, and a file found intact leaves the card",
         %{conn: conn} do
      restored = held!("A restored letter")
      {:ok, _} = Assets.record_verification(restored.asset, :mismatched)

      earlier = DateTime.add(DateTime.utc_now(), -3600, :second)

      Repo.update_all(
        from(v in Catalog.Verification, where: v.asset_id == ^restored.asset),
        set: [inserted_at: earlier, occurred_at: earlier]
      )

      {:ok, live, _html} = opened(conn)

      live |> element("#check-again-#{restored.asset}", "Check again") |> render_click()
      render_async(live)

      assert_enqueued(worker: VerifyAsset, args: %{asset_id: restored.asset})
      assert has_element?(live, "#damaged-mismatched-checking", "Checking")
      refute has_element?(live, "#check-again-#{restored.asset}")

      :ok = perform_job(VerifyAsset, %{asset_id: restored.asset})
      reread!(live)

      refute has_element?(live, "#damaged")
      assert has_element?(live, "#findings-checked", "1 file checked · none changed")
    end
  end

  describe "§16.1. The findings surface is a place in the shell" do
    test "the rail says this is the findings surface", %{conn: conn} do
      for address <- [~p"/findings", ~p"/findings/set-aside", ~p"/findings/cleared"] do
        {:ok, live, _html} = opened(conn, address)

        assert has_element?(live, ~s|#rail-findings[aria-current="page"]|)
        assert has_element?(live, ~s|#top-bar-findings[aria-current="page"]|)
      end
    end
  end

  defp opened(conn, at \\ "/findings") do
    :ok = Actor.set("")
    live(conn, at)
  end

  defp reread!(live) do
    case :sys.get_state(live.pid).socket.assigns.reread do
      {:idle, _read_at} -> :ok
      :due -> reread!(live)
    end
  end

  defp key!(kind) do
    [%{key: key}] = Findings.groups(kind, @anyone)
    key
  end

  defp aside_row(key, at),
    do: "#set-aside-position_taken-#{key}-#{DateTime.to_unix(at, :microsecond)}"

  defp offered_said({:act, _act, said}), do: said
  defp offered_said({:open, said, _at}), do: said

  defp cleared_by_person? do
    by = Repo.all(from f in Finding, where: not is_nil(f.cleared_at), select: f.cleared_by)
    by != [] and Principals.system!().id not in by
  end

  defp a_member!(name \\ nil) do
    person =
      if name do
        {:ok, %{res: person}} = Catalog.create_named_res(:person, name)
        person.id
      end

    {:ok, member} = Principals.create_principal(%{role: "member", person_id: person})
    member.id
  end

  defp sound!(root, path) do
    found!("category_undecided", lying!(root, path), %{
      "format" => "fmt/134",
      "media_class" => "audio"
    })
  end

  defp episode!(series, number) do
    episode = placed!("shows", "#{series}/s01e0#{number}.mkv", "television_episode")
    series!(series, [episode])

    found!("numbered_only_by_file_name", episode, %{"season" => 1, "episode" => number}, :place)
  end

  defp equated!(scheme) do
    item = placed!("music", "#{scheme}/01.flac", "music_recording").digital_item_id

    Ingest.record_finding(%{
      stage: :match,
      kind: "equated",
      permanent: true,
      digital_item_id: item,
      detail: %{"identifier" => %{"scheme" => scheme, "value" => "1"}}
    })
  end

  defp song!(title) do
    {:ok, %{work: work, manifestation: manifestation}} = Catalog.create_work(title)
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "music_recording", :automatic)
    {:ok, %{digital_item: holding}} = Catalog.create_digital_item(manifestation.id, title)
    holding.id
  end

  defp held!(name) do
    {:ok, %{work: work, manifestation: edition}} =
      Catalog.create_work(%{nomen_string: name, provenance: :automatic})

    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "scan", :automatic)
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

    %{work: work.id, asset: asset.id, name: name}
  end

  defp in_library!(%{asset: asset}, place) do
    {1, _} =
      Repo.update_all(from(a in Catalog.Asset, where: a.id == ^asset),
        set: [location: "library:#{place}"]
      )
  end

  defp days_ago(now, days), do: DateTime.add(now, -days * 86_400, :second)

  defp arrived_ago!(%{asset: asset} = held, days) do
    {1, _} =
      Repo.update_all(
        from(a in Catalog.Asset, where: a.id == ^asset),
        set: [inserted_at: days_ago(DateTime.utc_now(), days)]
      )

    held
  end

  defp recorded!(kind) do
    Ingest.record_finding(%{
      stage: :normalize,
      kind: kind,
      permanent: false,
      detail: %{},
      location: "a6/89/#{Ecto.UUID.generate()}",
      recorded_at: DateTime.utc_now()
    })
  end
end
