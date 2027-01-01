defmodule PluteusWeb.FindingKindLiveTest do
  @moduledoc "One kind of finding: its groups, what is done with the files of one, and one finding in full."

  use PluteusWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Pluteus.FindingFixtures

  alias Pluteus.Actor
  alias Pluteus.Annotations
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Findings
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.SayKind
  alias Pluteus.Ingest.SayKind.SaidFile
  alias Pluteus.Principals
  alias Pluteus.Repo

  @anyone %Profile{}
  @undecided "category_undecided"
  @taken "position_taken"

  setup %{conn: conn} do
    _system = Principals.system!()

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn}
  end

  describe "§16.1. Every finding of a kind is in a group, and each group leads to all it holds" do
    test "the groups are listed with their library, and the one chosen with its files",
         %{conn: conn} do
      [one, two] = for number <- 1..2, do: taken!("music", "Copper Tides/#{number}.flac")
      other = taken!("singles", "Lantern Bay/1.flac")

      {:ok, live, _html} = opened(conn, @taken)
      [%{key: tides}, %{key: bay}] = Findings.groups(@taken, @anyone)

      assert has_element?(live, "#findings-kind-title", "Place taken")
      assert has_element?(live, "#findings-kind-open", "3 open")
      assert has_element?(live, "#kind-group-#{tides}", "Copper Tides")
      assert has_element?(live, "#kind-group-#{tides}", "music")
      assert has_element?(live, "#kind-group-#{bay}", "singles")
      refute has_element?(live, "#kind-group")

      live |> element("#kind-group-#{tides}-link") |> render_click()
      assert_patch(live, "/findings/kinds/#{@taken}?group=#{tides}")

      assert has_element?(live, "#kind-group-#{tides}-link[aria-current]")
      for %{id: id} <- [one, two], do: assert(has_element?(live, "#choose-#{id}[checked]"))
      refute has_element?(live, "#finding-#{other.id}")
      assert has_element?(live, "#kind-set_aside", "Set aside 2")
    end

    test "the only group of a kind is chosen when the page opens", %{conn: conn} do
      one = taken!("music", "Copper Tides/1.flac")

      {:ok, live, _html} = opened(conn, @taken)

      assert has_element?(live, "#finding-#{one.id}", "1.flac")
      assert has_element?(live, "#finding-#{one.id}", "music/Copper Tides")
      refute has_element?(live, "#kind-all-set_aside")
    end

    test "a group in no library says so, and one in a library says it is one", %{conn: conn} do
      Ingest.record_finding(%{
        stage: :normalize,
        kind: @taken,
        permanent: false,
        detail: %{},
        location: "a6/89/#{Ecto.UUID.generate()}"
      })

      taken!("music", "Copper Tides/1.flac")
      found!(@taken, arrived!("Lantern Bay/1.flac"), %{}, :place)
      {:ok, live, _html} = opened(conn, @taken)

      said =
        for %{key: key, libraries: libraries, inbox: inbox} <- Findings.groups(@taken, @anyone),
            into: %{},
            do: {{libraries, inbox}, "#kind-group-#{key}"}

      assert has_element?(live, said[{["music"], false}], ~r/Library\s*music/)
      assert has_element?(live, said[{[], true}], "Inbox")
      refute has_element?(live, said[{[], true}], "Library")
      assert has_element?(live, said[{[], false}], "No library")
    end

    test "two findings about one holding are a row each, each with its own facts", %{conn: conn} do
      {:ok, tool} = Annotations.record_tool_version("measures", "1")

      {:ok, %{manifestation: measured}} =
        Catalog.create_work(%{nomen_string: "Dolphin Dance", provenance: :automatic})

      for detail <- [%{"output" => "no samples decoded"}, %{"samples" => 0}] do
        Ingest.record_finding(%{
          stage: :analyse,
          kind: "analysis_failed",
          permanent: true,
          detail: detail,
          input_id: measured.id,
          tool_version_id: tool.id
        })
      end

      for finding <- Ingest.open_findings() do
        {:ok, live, _html} = opened(conn, "analysis_failed")
        assert has_element?(live, "#findings-kind-open", "2 open")
        assert has_element?(live, "#finding-#{finding.id}-link", "Dolphin Dance")
        live |> element("#finding-#{finding.id}-link") |> render_click()

        said = if finding.detail["samples"], do: "Samples", else: "Output"
        assert has_element?(live, "#finding-card dt", said)
      end
    end

    test "what happened is said once for a step, and each step where there are two",
         %{conn: conn} do
      file = lying!("comics", "Copper Tides/01.cbz")
      for stage <- [:examine, :normalize], do: found!("archive_unreadable", file, %{}, stage)

      {:ok, live, _html} = opened(conn, "archive_unreadable")

      assert has_element?(live, "#kind-group dd", "Examining")
      assert has_element?(live, "#kind-group dd", "Making copies and previews")
    end

    test "a kind nothing is of says none are open", %{conn: conn} do
      {:ok, live, _html} = opened(conn, @taken)

      assert has_element?(live, "#findings-kind-open", "None open")
      refute has_element?(live, "#kind-groups")
    end

    test "a group everything has left says so, and is not an error", %{conn: conn} do
      taken!("music", "Copper Tides/1.flac")
      [%{key: key}] = Findings.groups(@taken, @anyone)
      1 = Findings.set_aside({:kind, @taken}, a_member!())

      {:ok, live, _html} = opened(conn, @taken, group: key)

      assert has_element?(live, "#kind-group-none", "None left open in this group")
    end

    test "a kind that is none is not found", %{conn: conn} do
      assert_error_sent(404, fn -> get(conn, ~p"/findings/kinds/nothing_known") end)
    end
  end

  describe "§16.4. Files of a group are set aside or tried again, less those unticked" do
    test "the count follows the ticks, and only the files ticked are acted on", %{conn: conn} do
      [one, two, three] = for number <- 1..3, do: taken!("music", "Copper Tides/#{number}.flac")

      {:ok, live, _html} = opened(conn, @taken)
      choose(live, [one, three])

      assert has_element?(live, "#choose-#{one.id}[checked]")
      refute has_element?(live, "#choose-#{two.id}[checked]")
      live |> element("#kind-set_aside", "Set aside 2") |> render_click()

      assert has_element?(live, "#last-decided", "2 set aside")
      assert has_element?(live, "#last-decided-open[href='/findings/set-aside']")
      assert has_element?(live, "#shell-announcement", "2 set aside")

      assert [%{id: left}] = Ingest.open_findings()
      assert left == two.id
      assert has_element?(live, "#choose-#{two.id}:not([checked])")
      assert has_element?(live, "#kind-set_aside[disabled]", "Set aside 0")
      assert by_person?(:set_aside_by, 2)
    end

    test "trying again clears them, as the person's", %{conn: conn} do
      for number <- 1..2, do: taken!("music", "Copper Tides/#{number}.flac")

      {:ok, live, _html} = opened(conn, @taken)
      live |> element("#kind-try_again", "Try 2 again") |> render_click()

      assert has_element?(live, "#last-decided", "2 to be tried again")
      assert has_element?(live, "#findings-kind-open", "None open")
      assert by_person?(:cleared_by, 2)
    end

    test "a group longer than its page is acted on whole, less what was unticked on any page",
         %{conn: conn} do
      findings = for number <- 101..152, do: taken!("music", "Copper Tides/#{number}.flac")
      [first | _rest] = findings
      last = List.last(findings)

      {:ok, live, _html} = opened(conn, @taken)
      assert has_element?(live, "#kind-files-list-shown", "50 of 52")
      assert has_element?(live, "#kind-set_aside", "Set aside 52")
      refute has_element?(live, "#finding-#{last.id}")

      choose(live, findings |> Enum.take(50) |> List.delete(first))
      assert has_element?(live, "#kind-set_aside", "Set aside 51")

      live |> element("#kind-files-list-more") |> render_click()
      refute has_element?(live, "#kind-files-list-more")
      refute has_element?(live, "#choose-#{first.id}[checked]")
      assert has_element?(live, "#choose-#{last.id}[checked]")

      choose(live, findings -- [first, last])
      live |> element("#kind-set_aside", "Set aside 50") |> render_click()

      assert Enum.sort(for f <- Ingest.open_findings(), do: f.id) ==
               Enum.sort([first.id, last.id])
    end

    test "a file unticked stays unticked when the page that held it is read again",
         %{conn: conn} do
      [one, two] = for number <- 1..2, do: taken!("music", "Copper Tides/#{number}.flac")

      {:ok, live, _html} = opened(conn, @taken)
      render_change(live, "choose", %{"except" => [one.id], "listed" => [two.id]})

      refute has_element?(live, "#choose-#{one.id}[checked]")
      refute has_element?(live, "#choose-#{two.id}[checked]")
      assert has_element?(live, "#kind-set_aside[disabled]", "Set aside 0")
    end

    test "files decided by somebody else meanwhile are left, and the page shows what is so",
         %{conn: conn} do
      [one, two] = for number <- 1..2, do: taken!("music", "Copper Tides/#{number}.flac")
      member = a_member!()

      {:ok, live, _html} = opened(conn, @taken)
      1 = Findings.set_aside({:findings, [one.id]}, member)
      live |> element("#kind-try_again", "Try 2 again") |> render_click()

      assert has_element?(live, "#last-decided", "1 to be tried again")
      assert %{set_aside_by: ^member, cleared_at: nil} = Repo.reload!(one)
      assert Repo.reload!(two).cleared_at
    end

    test "nothing left to decide says so", %{conn: conn} do
      taken!("music", "Copper Tides/1.flac")

      {:ok, live, _html} = opened(conn, @taken)
      1 = Findings.set_aside({:kind, @taken}, a_member!())
      live |> element("#kind-set_aside") |> render_click()

      assert has_element?(live, "#flash-error", "Already decided")
      assert has_element?(live, "#kind-group-none")
    end

    test "every group of a kind is acted on at once", %{conn: conn} do
      for folder <- ["Copper Tides", "Lantern Bay"], do: taken!("music", "#{folder}/1.flac")

      {:ok, live, _html} = opened(conn, @taken)
      live |> element("#kind-all-set_aside", "Set all aside") |> render_click()

      assert has_element?(live, "#last-decided", "2 set aside")
      assert Ingest.open_findings() == []
    end
  end

  describe "spec-04 §6.3. A person says what undecided files are" do
    test "pictures beside a book are offered as covers, drawn, and started with the count said",
         %{conn: conn} do
      placed!("books", "An Author/A Novel.epub", "ebook")
      cover = picture!("books", "An Author/A Novel.jpg")

      {:ok, live, _html} = opened(conn, @undecided)

      assert has_element?(live, "#say-cover_art[checked]")

      for kind <- SayKind.kinds([cover.id]),
          do: assert(has_element?(live, "#kind-choose input[name=say][value=#{kind}]"))

      assert has_element?(live, "#sample-#{cover.id} img[src='/findings/#{cover.id}/picture']")
      assert SayKind.runs(5) == []

      live |> element("#kind-say", "Add 1 cover") |> render_click()
      render_async(live)

      assert has_element?(live, "#last-decided", "Adding 1 cover")
      assert [%{id: run, kind: "cover_art", total: 1}] = SayKind.runs(5)
      assert has_element?(live, "#run-#{run}", "0 of 1")
    end

    test "nothing is added until a kind is chosen, and a file unticked is not among them",
         %{conn: conn} do
      [one, two] = for name <- ~w(a b), do: picture!("books", "Loose/#{name}.jpg")

      {:ok, live, _html} = opened(conn, @undecided)
      assert has_element?(live, "#kind-say[disabled]", "Add")

      live
      |> form("#kind-choose", %{"chosen" => [two.id], "say" => "photograph"})
      |> render_change()

      live |> element("#kind-say", "Add 1 photograph") |> render_click()
      render_async(live)

      assert [%{kind: "photograph", total: 1}] = SayKind.runs(5)
      assert [said] = Repo.all(from s in SaidFile, select: s.finding_id)
      assert said == two.id
      refute said == one.id
    end

    test "the kind asked for in the address is chosen, and one it cannot be is not",
         %{conn: conn} do
      picture!("books", "Loose/a.jpg")

      {:ok, live, _html} = opened(conn, @undecided, say: "scan")
      assert has_element?(live, "#say-scan[checked]")

      {:ok, live, _html} = opened(conn, @undecided, say: "audiobook")
      refute has_element?(live, "#kind-choose input[name=say][checked]")
      assert has_element?(live, "#kind-say[disabled]")
    end

    test "files already being added are not added twice, and it says so", %{conn: conn} do
      one = picture!("books", "Loose/a.jpg")

      {:ok, live, _html} = opened(conn, @undecided, say: "photograph")
      {:ok, _run} = SayKind.start(a_member!(), "scan", [one.id])
      live |> element("#kind-say") |> render_click()
      render_async(live)

      assert has_element?(live, "#flash-error", "Already being added")
      assert [%{kind: "scan"}] = SayKind.runs(5)
    end

    test "one decided meanwhile is not started", %{conn: conn} do
      one = picture!("books", "Loose/a.jpg")

      {:ok, live, _html} = opened(conn, @undecided, finding: one.id)
      live |> form("#finding-choose", %{"say" => "photograph"}) |> render_change()
      {:ok, _} = Ingest.clear_finding(one.id, a_member!())
      live |> element("#finding-say", "Add as photograph") |> render_click()
      render_async(live)

      assert has_element?(live, "#flash-error", "Already decided")
      assert has_element?(live, "#finding-state", "Cleared")
      assert SayKind.runs(5) == []
    end

    test "sound is not drawn", %{conn: conn} do
      found!(@undecided, lying!("music", "An Artist/01.mp3"), %{
        "format" => "fmt/134",
        "media_class" => "audio"
      })

      {:ok, live, _html} = opened(conn, @undecided)

      refute has_element?(live, "#kind-samples")
    end
  end

  describe "spec-03 §8.3. What was joined automatically" do
    test "is listed with each opening its pair, and Mark seen clears those ticked", %{conn: conn} do
      [{one, pair}, {other, _pair}] =
        for number <- 1..2, do: equated!("Song #{number}", "Song #{number}, live")

      {:ok, live, _html} = opened(conn, "equated")

      assert has_element?(live, "#finding-#{one.id}-link[href='/findings/pairs/#{pair}']")

      refute has_element?(live, "#kind-try_again")
      choose(live, [one])
      live |> element("#kind-seen", "Mark 1 seen") |> render_click()

      assert has_element?(live, "#last-decided", "1 seen")
      assert Repo.reload!(one).cleared_at
      refute Repo.reload!(other).cleared_at
    end

    test "one finding of it opens its pair too", %{conn: conn} do
      {one, pair} = equated!("Song", "Song, live")

      {:ok, live, _html} = opened(conn, "equated", finding: one.id)

      assert has_element?(live, "#finding-pair[href='/findings/pairs/#{pair}']", "Open the pair")
      assert has_element?(live, "#finding-seen", "Mark seen")
    end
  end

  describe "spec-04 §9. A damaged recording" do
    test "is played through again, in the words of the page of damaged recordings",
         %{conn: conn} do
      one =
        found!("recording_cut_short", lying!("music", "An Artist/An Album/1.mp3"), %{}, :play)

      {:ok, live, _html} = opened(conn, "recording_cut_short")
      assert has_element?(live, "#kind-recordings[href='/findings/recordings']")
      assert has_element?(live, "#kind-play_through", "Play 1 through again")

      {:ok, live, _html} = opened(conn, "recording_cut_short", finding: one.id)
      live |> element("#finding-play_through", "Play through again") |> render_click()

      assert has_element?(live, "#last-decided", "1 waiting to play through")
      assert Repo.reload!(one).cleared_at
    end
  end

  describe "§16.1. One finding says what was attempted, what happened and what may be done" do
    test "with its step, what it affects and its remedy", %{conn: conn} do
      live = finding!(conn, "text_is_not_utf8", %{}, location: "a6/89/a-file")

      for term <- ["Step", "Attempted", "What happened", "Affects", "Found", "What may be done"],
          do: assert(has_element?(live, "#finding-card dt", term))

      assert has_element?(live, "#finding-step", "Making copies and previews")
      assert has_element?(live, "#finding-card dd", "Extracting the text")
      assert has_element?(live, "#finding-card dd", "No text")
      assert has_element?(live, "#finding-card dd bdi", "storage/a6/89/a-file")
      assert has_element?(live, "#finding-card dd", "Make again")
      assert has_element?(live, "#finding-state", "Open")

      refute has_element?(live, "#findings", "text_is_not_utf8")
    end

    test "what it affects is a link to the holding it is about", %{conn: conn} do
      {:ok, %{work: work, manifestation: manifestation}} =
        Catalog.create_work(%{nomen_string: "A letter home", provenance: :automatic})

      live = finding!(conn, "text_is_not_utf8", %{}, input_id: manifestation.id)

      assert has_element?(
               live,
               ~s|#finding-affects a[href="/works/#{work.id}"]|,
               "A letter home"
             )
    end

    test "its cause is said from what it records, in words", %{conn: conn} do
      utf8 = finding!(conn, "text_is_not_utf8", %{"size" => 20_480, "invalid_at" => 4_812})

      assert has_element?(utf8, "#finding-card dt", "Invalid UTF-8 at byte")
      assert has_element?(utf8, "#finding-card dd", "4,812")
      assert has_element?(utf8, "#finding-card dd", "20,480 bytes")

      reader =
        finding!(conn, "text_reader_failed", %{
          "command" => "pdftotext",
          "status" => 1,
          "output" => "Syntax Error: Couldn't find trailer dictionary\n"
        })

      assert has_element?(reader, "#finding-card dd", "pdftotext")
      assert has_element?(reader, "#finding-card dt", "Exit status")

      assert has_element?(
               reader,
               "#finding-card dd",
               "Syntax Error: Couldn't find trailer dictionary"
             )

      for live <- [utf8, reader],
          raw <- ["invalid_at", "command", "status", "output"],
          do: refute(has_element?(live, "#finding-card dt", ~r/^\s*#{raw}\s*$/))
    end

    test "a tool's refusal is said in its own words, without the catalogue's identifiers",
         %{conn: conn} do
      refusal =
        {:ffprobe, 1, "Invalid data found when processing input"}
        |> FindingWords.cause()
        |> Map.merge(%{
          "subject" => Ecto.UUID.generate(),
          "profile" => "waveform-overview-1000",
          "ordinal" => 0
        })

      live = finding!(conn, "source_unprobeable", refusal)

      assert has_element?(live, "#finding-card dd", "ffprobe")
      assert has_element?(live, "#finding-card dt", "Exit status")
      assert has_element?(live, "#finding-card dd", "Invalid data found when processing input")
      refute has_element?(live, "#finding-card", "waveform-overview-1000")
      refute has_element?(live, "#finding-card dt", "subject")
    end

    test "a detail the registry does not list is an error, not a silent omission" do
      finding = %Finding{kind: "text_is_not_utf8", detail: %{"unheard_of" => 1}}

      assert_raise ArgumentError, ~r/unheard_of/, fn -> PluteusWeb.FindingFacts.facts(finding) end
    end

    test "a file in a library root is said by its path in that root's folder", %{conn: conn} do
      live =
        finding!(conn, "library_file_unreadable", FindingWords.cause(:eacces),
          stage: :acquire,
          location: "library:music:An Artist/An Album/01.flac"
        )

      assert has_element?(live, "#finding-title", "01.flac")
      assert has_element?(live, "#finding-affects bdi", "music/An Artist/An Album/01.flac")
      assert has_element?(live, "#finding-card dd", "permission denied")
      for raw <- [":eacces", "library:music:", "storage/"], do: refute(render(live) =~ raw)
    end

    test "a file nothing could decode says what its bytes show", %{conn: conn} do
      live =
        finding!(
          conn,
          "undecodable",
          %{
            "format" => "UNKNOWN",
            "bytes" => %{
              "format" => nil,
              "size" => 52_169_568,
              "begins" => "00000000",
              "empty" => 49_283_072,
              "data_from" => 20_971_520,
              "data_to" => 52_169_568
            }
          },
          stage: :examine,
          location: "library:music:An Artist/An Album/clip.mov"
        )

      for said <- [
            "Unrecognized format",
            "52,169,568 bytes",
            "49,283,072 bytes (94%)",
            "After 20,971,520 zero bytes, to the end",
            "00 00 00 00"
          ],
          do: assert(has_element?(live, "#finding-card dd", said))
    end

    test "a recording that stops early says the length it states and the length it plays",
         %{conn: conn} do
      bytes = %{
        "format" => "MPEG 1/2 Audio Layer 3",
        "size" => 11_223_040,
        "begins" => "49443304",
        "empty" => 0,
        "data_from" => 0,
        "data_to" => 11_223_040
      }

      [short, unwritten, misplaced] =
        for {kind, stated} <- [
              {"recording_cut_short",
               %{"stated_ms" => 280_600, "said" => "[error] Header missing"}},
              {"recording_partly_unwritten", %{}},
              {"recording_sound_misplaced",
               %{"stated_ms" => 280_600, "sound_ms" => 280_600, "sound_from" => 20_090_932}}
            ] do
          finding!(conn, kind, Map.merge(%{"decoded_ms" => 14_030, "bytes" => bytes}, stated),
            stage: :play,
            location: "library:music:An Artist/An Album/#{kind}.mp3"
          )
        end

      for said <- ["0:14 of 4:40", "Header missing", "11,223,040 bytes", "MPEG 1/2 Audio Layer 3"],
          do: assert(has_element?(short, "#finding-card dd", said))

      refute has_element?(short, "#finding-card dt", "Sound found")
      assert has_element?(unwritten, "#finding-card dd", "0:14")
      refute has_element?(unwritten, "#finding-card dd", "0:14 of")

      assert has_element?(
               misplaced,
               "#finding-card dd",
               "4:40, after the first 20,090,932 bytes"
             )

      for live <- [short, unwritten, misplaced],
          raw <- ["decoded_ms", "stated_ms", "data_from", "sound_from", "sound_ms"],
          do: refute(has_element?(live, "#finding-card dt", raw))
    end

    test "a count of bytes is said as a size", %{conn: conn} do
      for {detail, said} <- [{%{"bytes" => 0}, "0 bytes"}, {%{"size" => 1}, "1 byte"}] do
        live = finding!(conn, "waveform_has_no_samples", detail)

        assert has_element?(live, "#finding-card dt", "Size")
        assert has_element?(live, "#finding-card dd", said)
        refute has_element?(live, "#finding-card dt", "bytes")
      end
    end

    test "a place another episode holds is said as its season and episode", %{conn: conn} do
      {:ok, %{work: series, manifestation: arranged}} =
        Catalog.create_work(%{nomen_string: "Pinwheel", provenance: :automatic})

      {:ok, _} =
        Catalog.categorize(series.id, Place.category_scheme(), "television_series", :automatic)

      detail = %{"serial_manifestation_id" => arranged.id, "position" => 14_008}
      live = finding!(conn, @taken, detail, stage: :place)

      assert has_element?(live, "#finding-card dt", "Place")
      assert has_element?(live, "#finding-card dd", "Season 14, episode 8")
      refute has_element?(live, "#finding-card", "14,008")
    end

    test "a file of an undecided kind says its format and media by name, and is drawn",
         %{conn: conn} do
      one = picture!("books", "Loose/Back.jpg")

      {:ok, live, _html} = opened(conn, @undecided, finding: one.id)

      assert has_element?(live, "#finding-card dd", "JPEG")
      assert has_element?(live, "#finding-card dd", "Picture")
      assert has_element?(live, "#finding-picture[src='/findings/#{one.id}/picture'][alt]")
      refute has_element?(live, "#finding-card dd", ~r/fmt\/|^\s*image\s*$/)
    end

    test "§7. its title is the file's name, in the direction of its own first letter",
         %{conn: conn} do
      one = taken!("music", "Copper Tides/1.flac")

      {:ok, live, _html} = opened(conn, @taken, finding: one.id)

      assert has_element?(live, "h1#finding-title[dir=auto]", ~r/\A\s*1\.flac\s*\z/)
    end

    test "it is set aside and reopened by a person, who is named with when", %{conn: conn} do
      one = taken!("music", "Copper Tides/1.flac")

      {:ok, live, _html} = opened(conn, @taken, finding: one.id)
      live |> element("#finding-set_aside", "Set aside") |> render_click()

      assert has_element?(live, "#last-decided", "1 set aside")
      assert has_element?(live, "#last-decided-open[href='/findings/set-aside']")
      assert has_element?(live, "#finding-state", ~r/Set aside .* · No person/)
      refute has_element?(live, "#finding-set_aside")

      live |> element("#finding-reopen", "Reopen") |> render_click()
      assert has_element?(live, "#finding-state", "Open")
      assert %{set_aside_at: nil, reopened_by: by} = Repo.reload!(one)
      refute by in [nil, Principals.system!().id]
    end

    test "one decided by somebody else meanwhile says so and shows their decision",
         %{conn: conn} do
      one = taken!("music", "Copper Tides/1.flac")
      member = a_member!("Ada Lovelace")

      {:ok, live, _html} = opened(conn, @taken, finding: one.id)
      {:ok, _} = Ingest.clear_finding(one.id, member)
      live |> element("#finding-set_aside") |> render_click()

      assert has_element?(live, "#flash-error", "Already decided")
      assert has_element?(live, "#finding-state", ~r/Cleared .* · #{isolated("Ada Lovelace")}/)
    end

    test "one of another kind, or none at all, is not found", %{conn: conn} do
      one = taken!("music", "Copper Tides/1.flac")

      for {kind, id} <- [
            {@undecided, one.id},
            {@taken, Ecto.UUID.generate()},
            {@taken, "not an id"}
          ],
          do:
            assert_error_sent(404, fn ->
              get(conn, ~p"/findings/kinds/#{kind}?#{[finding: id]}")
            end)
    end
  end

  defp opened(conn, kind, params \\ []) do
    :ok = Actor.set("")
    live(conn, ~p"/findings/kinds/#{kind}?#{params}")
  end

  defp finding!(conn, kind, detail, opts \\ []) do
    about =
      if opts[:location] || opts[:input_id],
        do: Map.new(Keyword.take(opts, [:location, :input_id])),
        else: %{location: "a6/89/#{Ecto.UUID.generate()}"}

    {:ok, principal} = Principals.create_principal(%{role: "member"})

    finding =
      Actor.as(principal.id, fn ->
        Ingest.record_finding(
          Map.merge(about, %{
            stage: Keyword.get(opts, :stage, :normalize),
            kind: kind,
            permanent: false,
            detail: detail
          })
        )
      end)

    {:ok, live, _html} = opened(conn, kind, finding: finding.id)
    live
  end

  defp choose(live, findings) do
    live
    |> form("#kind-choose", %{"chosen" => Enum.map(findings, & &1.id)})
    |> render_change()
  end

  defp taken!(root, path), do: found!(@taken, lying!(root, path), %{}, :place)

  defp by_person?(field, count) do
    by =
      Repo.all(from f in Finding, where: not is_nil(field(f, ^field)), select: field(f, ^field))

    length(by) == count and Principals.system!().id not in by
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

  defp equated!(one, other) do
    member = a_member!()
    [kept, joined] = for title <- [one, other], do: song!(title)
    {:ok, pair} = Dedup.propose(kept, joined, member)
    {:ok, _} = Dedup.decide(pair.id, :same_work, member, kept: kept)

    finding =
      Ingest.record_finding(%{
        stage: :match,
        kind: "equated",
        permanent: true,
        digital_item_id: kept,
        detail: %{"candidate" => pair.id}
      })

    {finding, pair.id}
  end

  defp song!(title) do
    {:ok, %{work: work, manifestation: manifestation}} = Catalog.create_work(title)
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "music_recording", :automatic)
    {:ok, %{digital_item: holding}} = Catalog.create_digital_item(manifestation.id, title)
    holding.id
  end
end
