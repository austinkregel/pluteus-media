defmodule PluteusWeb.FindingsLiveTest do
  @moduledoc "The findings surface."

  use PluteusWeb.ConnCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Ecto.Query, only: [from: 2]
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals
  alias Pluteus.StorageFixtures
  alias Pluteus.StorageServices
  alias Pluteus.Workers.VerifyAsset

  setup %{conn: conn} do
    _system = Principals.system!()

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn}
  end

  describe "§16.1. A failure reaches a person" do
    test "a finding is listed, grouped by what went wrong", %{conn: conn} do
      recorded("text_is_not_utf8")

      {:ok, live, html} = live(conn, ~p"/findings")

      assert html =~ "1 finding"

      assert has_element?(live, "#group-normalize-text_is_not_utf8 h3", "Text not UTF-8")
    end

    test "a finding says its step, what was attempted, what happened, what it affects and what may be done",
         %{conn: conn} do
      recorded("text_is_not_utf8")

      {:ok, live, _html} = live(conn, ~p"/findings")
      card = "#group-normalize-text_is_not_utf8"

      for term <- ["Step", "Attempted", "What happened", "Affects", "What may be done"] do
        assert has_element?(live, "#{card} dt", term)
      end

      assert has_element?(live, "#{card}-step", "Making copies and previews")
      assert has_element?(live, "#{card} dd", "Extracting the text")
      assert has_element?(live, "#{card} dd", "No text")
      assert has_element?(live, "#{card} dd bdi", "storage/a6/89/")
      assert has_element?(live, "#{card} dd", "Make again")

      refute has_element?(live, card, "text_is_not_utf8")
    end

    test "a finding's cause is said from what it records, in words", %{conn: conn} do
      Ingest.record_finding(%{
        stage: :normalize,
        kind: "text_is_not_utf8",
        permanent: false,
        detail: %{"size" => 20_480, "invalid_at" => 4_812},
        location: "a6/89/#{Ecto.UUID.generate()}"
      })

      Ingest.record_finding(%{
        stage: :normalize,
        kind: "text_reader_failed",
        permanent: false,
        detail: %{
          "command" => "pdftotext",
          "status" => 1,
          "output" => "Syntax Error: Couldn't find trailer dictionary\n"
        },
        location: "a6/89/#{Ecto.UUID.generate()}"
      })

      {:ok, live, _html} = live(conn, ~p"/findings")
      utf8 = "#group-normalize-text_is_not_utf8 [data-facts]"
      reader = "#group-normalize-text_reader_failed [data-facts]"

      assert has_element?(live, "#{utf8} dt", "Invalid UTF-8 at byte")
      assert has_element?(live, "#{utf8} dd", "4,812")
      assert has_element?(live, "#{utf8} dd", "20,480 bytes")
      assert has_element?(live, "#{reader} dd", "pdftotext")
      assert has_element?(live, "#{reader} dt", "Exit status")
      assert has_element?(live, "#{reader} dd", "Syntax Error: Couldn't find trailer dictionary")

      for raw <- ["invalid_at", "command", "status", "output"] do
        refute has_element?(live, "#findings dt", ~r/^\s*#{raw}\s*$/)
      end
    end

    test "a tool's refusal is said in its own words, without the catalogue's identifiers",
         %{conn: conn} do
      Ingest.record_finding(%{
        stage: :normalize,
        kind: "source_unprobeable",
        permanent: false,
        detail:
          Map.merge(
            Ingest.FindingWords.cause({:ffprobe, 1, "Invalid data found when processing input"}),
            %{
              "subject" => Ecto.UUID.generate(),
              "profile" => "waveform-overview-1000",
              "ordinal" => 0
            }
          ),
        location: "a6/89/#{Ecto.UUID.generate()}"
      })

      {:ok, live, _html} = live(conn, ~p"/findings")
      facts = "#group-normalize-source_unprobeable [data-facts]"

      assert has_element?(live, "#{facts} dd", "ffprobe")
      assert has_element?(live, "#{facts} dt", "Exit status")
      assert has_element?(live, "#{facts} dd", "Invalid data found when processing input")
      refute has_element?(live, facts, "waveform-overview-1000")
      refute has_element?(live, "#findings dt", "subject")
    end

    test "one kind found at two steps is a group for each, each saying its step",
         %{conn: conn} do
      for {stage, location} <- [
            examine: "library:music:An Artist/An Album/01.cbz",
            normalize: "a6/89/#{Ecto.UUID.generate()}"
          ] do
        Ingest.record_finding(%{
          stage: stage,
          kind: "archive_unreadable",
          permanent: false,
          detail: %{},
          location: location
        })
      end

      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, "#group-examine-archive_unreadable-step", "Examining")

      assert has_element?(
               live,
               "#group-normalize-archive_unreadable-step",
               "Making copies and previews"
             )
    end

    test "a detail the registry does not list is an error, not a silent omission" do
      finding = %Ingest.Finding{kind: "text_is_not_utf8", detail: %{"unheard_of" => 1}}

      assert_raise ArgumentError, ~r/unheard_of/, fn -> PluteusWeb.FindingFacts.facts(finding) end
    end

    test "what a finding affects is a link to the holding it is about", %{conn: conn} do
      {:ok, %{work: work, manifestation: manifestation}} =
        Pluteus.Catalog.create_work(%{nomen_string: "A letter home", provenance: :automatic})

      Ingest.record_finding(%{
        stage: :normalize,
        kind: "text_is_not_utf8",
        permanent: false,
        detail: %{},
        input_id: manifestation.id
      })

      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(
               live,
               ~s|#group-normalize-text_is_not_utf8 dd a[href="/works/#{work.id}"]|,
               "A letter home"
             )
    end

    test "a file in a library root is said by its path in that root's folder", %{conn: conn} do
      Ingest.record_finding(%{
        stage: :acquire,
        kind: "library_file_unreadable",
        permanent: false,
        detail: Ingest.FindingWords.cause(:eacces),
        location: "library:music:An Artist/An Album/01.flac"
      })

      {:ok, live, _html} = live(conn, ~p"/findings")
      card = "#group-acquire-library_file_unreadable"

      assert has_element?(live, "#{card} dd bdi", "music/An Artist/An Album/01.flac")
      assert has_element?(live, "#{card} [data-facts] dd", "permission denied")
      refute has_element?(live, card, ":eacces")
      refute has_element?(live, card, "library:music:")
      refute has_element?(live, card, "in the library's")
      refute has_element?(live, card, "storage/")
    end

    test "a file nothing could decode says what its bytes show", %{conn: conn} do
      Ingest.record_finding(%{
        stage: :examine,
        kind: "undecodable",
        permanent: false,
        location: "library:music:An Artist/An Album/clip.mov",
        detail: %{
          "format" => "UNKNOWN",
          "bytes" => %{
            "format" => nil,
            "size" => 52_169_568,
            "begins" => "00000000",
            "empty" => 49_283_072,
            "data_from" => 20_971_520,
            "data_to" => 52_169_568
          }
        }
      })

      {:ok, live, _html} = live(conn, ~p"/findings")
      shown = "#group-examine-undecodable [data-facts]"

      assert has_element?(live, "#{shown} dd", "Unrecognized format")
      assert has_element?(live, "#{shown} dd", "52,169,568 bytes")
      assert has_element?(live, "#{shown} dd", "49,283,072 bytes (94%)")
      assert has_element?(live, "#{shown} dd", "After 20,971,520 zero bytes, to the end")
      assert has_element?(live, "#{shown} dd", "00 00 00 00")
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

      for {kind, stated} <- [
            {"recording_cut_short",
             %{"stated_ms" => 280_600, "said" => "[error] Header missing"}},
            {"recording_partly_unwritten", %{}},
            {"recording_sound_misplaced",
             %{"stated_ms" => 280_600, "sound_ms" => 280_600, "sound_from" => 20_090_932}}
          ] do
        Ingest.record_finding(%{
          stage: :play,
          kind: kind,
          permanent: true,
          location: "library:music:An Artist/An Album/#{kind}.mp3",
          detail: Map.merge(%{"decoded_ms" => 14_030, "bytes" => bytes}, stated)
        })
      end

      {:ok, live, _html} = live(conn, ~p"/findings")
      short = "#group-play-recording_cut_short"
      unwritten = "#group-play-recording_partly_unwritten"

      assert has_element?(live, "#{short} [data-facts] dd", "0:14 of 4:40")
      assert has_element?(live, "#{short} [data-facts] dd", "Header missing")
      assert has_element?(live, "#{short} [data-facts] dd", "11,223,040 bytes")
      assert has_element?(live, "#{short} [data-facts] dd", "MPEG 1/2 Audio Layer 3")
      assert has_element?(live, "#{unwritten} [data-facts] dd", "0:14")
      refute has_element?(live, "#{unwritten} [data-facts] dd", "0:14 of")
      refute has_element?(live, "#{short} [data-facts] dt", "Sound found")

      assert has_element?(
               live,
               "#group-play-recording_sound_misplaced [data-facts] dd",
               "4:40, after the first 20,090,932 bytes"
             )

      for raw <- ["decoded_ms", "stated_ms", "data_from", "sound_from", "sound_ms"] do
        refute has_element?(live, "#findings dt", raw)
      end
    end

    test "a count of bytes another kind of finding carries is said as a size", %{conn: conn} do
      for detail <- [%{"bytes" => 0}, %{"size" => 1}] do
        Ingest.record_finding(%{
          stage: :normalize,
          kind: "waveform_has_no_samples",
          permanent: false,
          location: "a6/89/#{Ecto.UUID.generate()}",
          detail: detail
        })
      end

      {:ok, live, _html} = live(conn, ~p"/findings")
      facts = "#group-normalize-waveform_has_no_samples [data-facts]"

      assert has_element?(live, "#{facts} dt", "Size")
      assert has_element?(live, "#{facts} dd", "0 bytes")
      assert has_element?(live, "#{facts} dd", "1 byte")
      refute has_element?(live, "#{facts} dt", "bytes")
    end

    test "a holding two findings affect is listed once, with each finding's facts beneath it",
         %{conn: conn} do
      {:ok, tool} = Pluteus.Annotations.record_tool_version("measures", "1")

      {:ok, %{work: work, manifestation: measured}} =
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

      {:ok, live, html} = live(conn, ~p"/findings")
      card = "#group-analyse-analysis_failed"

      assert html =~ "2 findings"

      for listed <- ["#{card} dd", "#records-analyse-analysis_failed"] do
        assert links(live, ~s|#{listed} a[href^="/works/#{work.id}"]|) == 1
      end

      assert has_element?(live, "#records-analyse-analysis_failed dd", "no samples decoded")
      assert has_element?(live, "#records-analyse-analysis_failed dt", "Samples")

      for finding <- Ingest.open_findings() do
        assert has_element?(live, "#records-analyse-analysis_failed #clear-#{finding.id}")
      end
    end

    test "the count past the first five holdings is a count of the holdings left, not their lines",
         %{conn: conn} do
      for number <- 1..7 do
        Ingest.record_finding(%{
          stage: :acquire,
          kind: "library_file_unreadable",
          permanent: false,
          detail: Ingest.FindingWords.cause(:eacces),
          location: "library:music:An Artist/An Album/0#{number}.flac"
        })
      end

      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, "#group-acquire-library_file_unreadable-rest summary", "2 more")
    end

    test "a place another episode holds is said as its season and episode", %{conn: conn} do
      {:ok, %{work: series, manifestation: arranged}} =
        Catalog.create_work(%{nomen_string: "King of the Hill", provenance: :automatic})

      {:ok, _} =
        Catalog.categorize(series.id, Place.category_scheme(), "television_series", :automatic)

      Ingest.record_finding(%{
        stage: :place,
        kind: "position_taken",
        permanent: true,
        detail: %{"serial_manifestation_id" => arranged.id, "position" => 14_008},
        location: "a6/89/#{Ecto.UUID.generate()}"
      })

      {:ok, live, _html} = live(conn, ~p"/findings")
      facts = "#group-place-position_taken [data-facts]"

      assert has_element?(live, "#{facts} dt", "Place")
      assert has_element?(live, "#{facts} dd", "Season 14, episode 8")
      refute has_element?(live, facts, "14,008")
    end

    test "a file of an undecided kind says its format and media by name", %{conn: conn} do
      Ingest.record_finding(%{
        stage: :identify,
        kind: "category_undecided",
        permanent: false,
        detail: %{"format" => "x-fmt/391", "media_class" => "image"},
        location: "library:music:An Artist/An Album/Scan/Back.jpg"
      })

      {:ok, live, _html} = live(conn, ~p"/findings")
      facts = "#group-identify-category_undecided [data-facts]"

      assert has_element?(live, "#{facts} dd", "JPEG")
      assert has_element?(live, "#{facts} dd", "Picture")
      refute has_element?(live, facts, "x-fmt/391")
      refute has_element?(live, "#{facts} dd", ~r/^\s*image\s*$/)
    end

    test "a group's findings are cleared together", %{conn: conn} do
      recorded("text_is_not_utf8")
      recorded("text_is_not_utf8")

      {:ok, live, _html} = live(conn, ~p"/findings")

      live
      |> element("#clear-group-normalize-text_is_not_utf8", "Clear all 2")
      |> render_click()

      refute has_element?(live, "#group-normalize-text_is_not_utf8")
      assert Ingest.open_findings() == []
    end

    test "nothing outstanding says so", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/findings")

      assert html =~ "Nothing outstanding"
    end
  end

  describe "spec-03 §5.3. Files not checked within their interval" do
    test "the card says how many, since when, and which holdings, and the page counts them",
         %{conn: conn} do
      never = "A letter never checked" |> held!() |> arrived!(95)
      lapsed = held!("A letter checked long ago")
      recent = held!("A letter checked a while ago")
      now = DateTime.utc_now()

      {:ok, _} = Assets.record_verification(lapsed.asset, :verified, days_ago(now, 131))
      {:ok, _} = Assets.record_verification(recent.asset, :verified, days_ago(now, 100))

      {:ok, live, html} = live(conn, ~p"/findings")

      assert html =~ "3 files overdue for a check"

      assert has_element?(live, "#unverified-title", "Not checked within their interval")
      assert has_element?(live, "#unverified dd", "Scheduled integrity check")
      assert has_element?(live, "#unverified-happened", "Oldest overdue 41 days")
      refute has_element?(live, "#unverified-happened", "damaged")
      refute has_element?(live, "#unverified", "nobody")
      assert has_element?(live, "#unverified-affects", "3 holdings")

      for %{work: work, name: name} <- [never, lapsed, recent] do
        assert has_element?(live, ~s|#unverified a[href^="/works/#{work}"]|, name)
      end

      assert has_element?(live, "#verify-now", "Verify now")
    end

    test "a file that arrived within its interval and waits for its first check is not on it",
         %{conn: conn} do
      held!("A letter that arrived today")

      {:ok, live, html} = live(conn, ~p"/findings")

      refute has_element?(live, "#unverified")
      assert html =~ "Nothing outstanding"
    end

    test "Verify now queues a check of each, and a file found intact leaves the card",
         %{conn: conn} do
      one = "A letter" |> held!() |> arrived!(95)
      other = "Another letter" |> held!() |> arrived!(95)

      {:ok, live, _html} = live(conn, ~p"/findings")

      live |> element("#verify-now") |> render_click()

      assert_enqueued(worker: VerifyAsset, args: %{asset_id: one.asset})
      assert_enqueued(worker: VerifyAsset, args: %{asset_id: other.asset})
      assert has_element?(live, "#unverified-checking", "Checking all 2")
      refute has_element?(live, "#verify-now")

      :ok = perform_job(VerifyAsset, %{asset_id: one.asset})
      _ = :sys.get_state(live.pid)

      assert has_element?(live, "#unverified-happened", "Oldest overdue 5 days")
      assert has_element?(live, "#unverified-affects", "1 holding")
      refute has_element?(live, ~s|#unverified a[href^="/works/#{one.work}"]|)

      :ok = perform_job(VerifyAsset, %{asset_id: other.asset})
      _ = :sys.get_state(live.pid)

      refute has_element?(live, "#unverified")
      assert render(live) =~ "Nothing outstanding"
    end

    test "a file whose check found it damaged is not said to be merely unchecked",
         %{conn: conn} do
      damaged = "A damaged letter" |> held!() |> arrived!(95)
      {:ok, _} = Assets.record_verification(damaged.asset, :mismatched)

      {:ok, live, _html} = live(conn, ~p"/findings")

      refute has_element?(live, "#unverified")
    end

    test "a file checked within its interval is not on the card", %{conn: conn} do
      checked = "A letter" |> held!() |> arrived!(95)
      {:ok, _} = Assets.record_verification(checked.asset, :verified)

      {:ok, live, html} = live(conn, ~p"/findings")

      refute has_element?(live, "#unverified")
      assert html =~ "Nothing outstanding"
    end
  end

  describe "spec-03 §5.4. Files a check found damaged" do
    test "a file whose bytes changed is listed with its holding and where it is kept",
         %{conn: conn} do
      changed = held!("A changed letter")
      {:ok, _} = Assets.record_verification(changed.asset, :mismatched)
      location = Pluteus.Repo.get!(Pluteus.Catalog.Asset, changed.asset).location

      {:ok, live, html} = live(conn, ~p"/findings")

      assert html =~ "1 damaged file"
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

      assert has_element?(live, "#rail-findings-count", "1 to decide")
      refute has_element?(live, "#unverified")
    end

    test "a file that could not be read is a card of its own, with the file error that stopped the read",
         %{conn: conn} do
      gone = held!("A letter whose file is gone")
      location = Pluteus.Repo.get!(Pluteus.Catalog.Asset, gone.asset).location
      :ok = Pluteus.Storage.delete(location)
      {:ok, _} = Assets.verify(gone.asset)

      {:ok, live, _html} = live(conn, ~p"/findings")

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
               "Make its storage reachable, or restore it from backup"
             )

      refute has_element?(live, "#damaged-mismatched")
    end

    test "a library file whose bytes changed is a card of its own, saying it may be rewritten",
         %{conn: conn} do
      owned = held!("A changed letter")
      in_library = held!("A retagged song")

      Pluteus.Repo.update_all(
        from(a in Pluteus.Catalog.Asset, where: a.id == ^in_library.asset),
        set: [location: "library:music:An Artist/An Album/01.flac"]
      )

      {:ok, _} = Assets.record_verification(owned.asset, :mismatched)
      {:ok, _} = Assets.record_verification(in_library.asset, :mismatched)

      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, "#damaged-mismatched #damaged-file-#{owned.asset}")
      refute has_element?(live, "#damaged-mismatched #damaged-file-#{in_library.asset}")
      assert has_element?(live, "#damaged-rewritten #damaged-file-#{in_library.asset}")

      assert has_element?(live, "#damaged-rewritten-title", "Changed in the library's folders")

      assert has_element?(
               live,
               "#damaged-rewritten-happened",
               "Size and modification time unchanged"
             )

      refute has_element?(live, "#damaged-rewritten-happened", "Bytes differ")

      assert has_element?(live, "#damaged-rewritten-remedy", "a new modification time")

      assert has_element?(
               live,
               "#damaged-file-#{in_library.asset} bdi",
               "music/An Artist/An Album/01.flac"
             )

      refute has_element?(live, "#damaged-file-#{in_library.asset}", "library:music:")

      live |> element("#check-again-rewritten") |> render_click()
      assert_enqueued(worker: VerifyAsset, args: %{asset_id: in_library.asset})
      refute_enqueued(worker: VerifyAsset, args: %{asset_id: owned.asset})
    end

    test "a check of a library file with no storage service connected says it waits for one",
         %{conn: conn} do
      song = held!("A song")

      Pluteus.Repo.update_all(
        from(a in Pluteus.Catalog.Asset, where: a.id == ^song.asset),
        set: [location: "library:library:An Artist/01.flac"]
      )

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

      Pluteus.Repo.update_all(
        from(v in Pluteus.Catalog.Verification, where: v.asset_id == ^restored.asset),
        set: [inserted_at: earlier, occurred_at: earlier]
      )

      {:ok, live, _html} = live(conn, ~p"/findings")

      live |> element("#check-again-mismatched") |> render_click()

      assert_enqueued(worker: VerifyAsset, args: %{asset_id: restored.asset})

      assert has_element?(live, "#damaged-mismatched-checking", "Checking")

      refute has_element?(live, "#check-again-mismatched")

      :ok = perform_job(VerifyAsset, %{asset_id: restored.asset})
      _ = :sys.get_state(live.pid)

      refute has_element?(live, "#damaged-mismatched")
      assert render(live) =~ "Nothing outstanding"
    end
  end

  describe "§16.1. The findings surface is a place in the shell" do
    test "the rail says this is the findings surface", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, ~s|#rail-findings[aria-current="page"]|)
      assert has_element?(live, ~s|#top-bar-findings[aria-current="page"]|)
      refute has_element?(live, "#findings-vocabulary")
    end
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

  defp days_ago(now, days), do: DateTime.add(now, -days * 86_400, :second)

  defp links(live, selector) do
    live |> render() |> LazyHTML.from_document() |> LazyHTML.query(selector) |> Enum.count()
  end

  defp arrived!(%{asset: asset} = held, days) do
    {1, _} =
      Pluteus.Repo.update_all(
        from(a in Catalog.Asset, where: a.id == ^asset),
        set: [inserted_at: days_ago(DateTime.utc_now(), days)]
      )

    held
  end

  defp recorded(kind) do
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
