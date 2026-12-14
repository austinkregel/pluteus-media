defmodule PluteusWeb.FindingsLiveTest do
  @moduledoc """
  The findings surface ([spec-10] §16.1), and the vocabulary it carries.

  §16.1 puts a failure where it can be seen rather than in a log, and §5.2 fixes what a
  surface may say about a value that is not there. The vocabulary is on this surface
  because this is where a person comes when something is not as they expected, and the
  difference between *nobody looked* and *a tool tried and could not* is the difference
  between waiting and acting.
  """

  use PluteusWeb.ConnCase, async: true
  use Oban.Testing, repo: Pluteus.Jobs.Repo

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals
  alias Pluteus.StorageFixtures
  alias Pluteus.Workers.VerifyAsset
  alias PluteusWeb.Absence

  setup %{conn: conn} do
    _system = Principals.system!()

    # §4.1 forks this address on what was asked for, and `*/*` is not HTML: without the
    # header the request is answered as the representation and there is no session.
    conn =
      conn
      |> through_proxy(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn}
  end

  describe "§16.1. A failure reaches a person" do
    test "a finding is listed, grouped by what went wrong", %{conn: conn} do
      recorded("text_is_not_utf8")

      {:ok, live, html} = live(conn, ~p"/findings")

      assert html =~ "One finding."

      assert has_element?(
               live,
               "#group-normalize-text_is_not_utf8 h3",
               "characters could not be read"
             )
    end

    test "a finding says what was attempted, what happened, what it affects and what may be done",
         %{conn: conn} do
      recorded("text_is_not_utf8")

      {:ok, live, _html} = live(conn, ~p"/findings")
      card = "#group-normalize-text_is_not_utf8"

      for term <- ["Attempted", "What happened", "Affects", "What may be done"] do
        assert has_element?(live, "#{card} dt", term)
      end

      assert has_element?(live, "#{card} dd", "Extracting the text of a document")
      assert has_element?(live, "#{card} dd", "only its text could not be read")
      assert has_element?(live, "#{card} dd", "in storage")
      assert has_element?(live, "#{card} dd", "not made again until this is cleared")

      # The raw kind is never what a person reads.
      refute has_element?(live, card, "text_is_not_utf8")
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
        detail: %{reason: ":eacces"},
        location: "library:music:An Artist/An Album/01.flac"
      })

      {:ok, live, _html} = live(conn, ~p"/findings")
      card = "#group-acquire-library_file_unreadable"

      assert has_element?(live, "#{card} dd bdi", "An Artist/An Album/01.flac")
      assert has_element?(live, "#{card} dd", "in the library's music folder")
      refute has_element?(live, card, "library:music:")
      refute has_element?(live, card, "in storage")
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
      shown = "#group-examine-undecodable [data-bytes]"

      assert has_element?(live, "#{shown} dd", "Not a format that is recognized")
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

      assert has_element?(live, "#{short} [data-lengths] dd", "4:40")
      assert has_element?(live, "#{short} [data-lengths] dd", "0:14")
      assert has_element?(live, "#{short} [data-lengths] dd", "Header missing")
      assert has_element?(live, "#{short} [data-bytes] dd", "11,223,040 bytes")
      assert has_element?(live, "#{unwritten} [data-lengths] dd", "The file does not say")
      refute has_element?(live, "#{short} [data-lengths] dt", "Sound found")

      assert has_element?(
               live,
               "#group-play-recording_sound_misplaced [data-lengths] dd",
               "4:40, after the first 20,090,932 bytes"
             )

      for raw <- ["decoded_ms", "stated_ms", "data_from", "sound_from", "sound_ms"] do
        refute has_element?(live, "#findings dt", raw)
      end
    end

    test "a count of bytes another kind of finding carries is said as a count", %{conn: conn} do
      Ingest.record_finding(%{
        stage: :normalize,
        kind: "waveform_has_no_samples",
        permanent: false,
        location: "a6/89/#{Ecto.UUID.generate()}",
        detail: %{"bytes" => 0}
      })

      {:ok, live, _html} = live(conn, ~p"/findings")
      card = "#group-normalize-waveform_has_no_samples"

      assert has_element?(live, "#{card} dt", "bytes")
      refute has_element?(live, "#{card} [data-bytes]")
    end

    test "a group's findings are cleared together", %{conn: conn} do
      recorded("text_is_not_utf8")
      recorded("text_is_not_utf8")

      {:ok, live, _html} = live(conn, ~p"/findings")

      live
      |> element("#clear-group-normalize-text_is_not_utf8", "Clear all two")
      |> render_click()

      refute has_element?(live, "#group-normalize-text_is_not_utf8")
      assert Ingest.open_findings() == []
    end

    test "nothing outstanding says so", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/findings")

      assert html =~ "Nothing is outstanding."
    end
  end

  # spec-03 §5.3: unverified is not corrupt, it is not knowing, and not knowing is the
  # state that silently becomes loss. It is one card, ended by a check rather than cleared.
  describe "spec-03 §5.3. Files not checked within their interval" do
    test "the card says how many, since when, and which holdings, and the page counts them",
         %{conn: conn} do
      # The interval runs from a file's last good check, or from its arrival where it has
      # never been checked.
      never = "A letter never checked" |> held!() |> arrived!(95)
      lapsed = held!("A letter checked long ago")
      recent = held!("A letter checked a while ago")
      now = DateTime.utc_now()

      {:ok, _} = Assets.record_verification(lapsed.asset, :verified, days_ago(now, 131))
      {:ok, _} = Assets.record_verification(recent.asset, :verified, days_ago(now, 100))

      {:ok, live, html} = live(conn, ~p"/findings")

      assert html =~ "Three files not checked within their interval."

      assert has_element?(live, "#unverified-title", "Not checked within their interval")
      assert has_element?(live, "#unverified dd", "Scheduled integrity check")
      assert has_element?(live, "#unverified-happened", "Three files are past their interval.")
      assert has_element?(live, "#unverified-happened", "not known to be damaged")
      refute has_element?(live, "#unverified", "nobody")
      assert has_element?(live, "#unverified-affects", "3 holdings, oldest overdue 41 days")

      # Each by its name, leading to the surface its holding opens on.
      for %{work: work, name: name} <- [never, lapsed, recent] do
        assert has_element?(live, ~s|#unverified a[href^="/works/#{work}"]|, name)
      end

      assert has_element?(live, "#verify-now", "Verify now")
    end

    # A file waiting for its first check is due one, and the schedule reaches it; it is not
    # late until its interval has passed since it arrived.
    test "a file that arrived within its interval and waits for its first check is not on it",
         %{conn: conn} do
      held!("A letter that arrived today")

      {:ok, live, html} = live(conn, ~p"/findings")

      refute has_element?(live, "#unverified")
      assert html =~ "Nothing is outstanding."
    end

    test "Verify now queues a check of each, and a file found intact leaves the card",
         %{conn: conn} do
      one = "A letter" |> held!() |> arrived!(95)
      other = "Another letter" |> held!() |> arrived!(95)

      {:ok, live, _html} = live(conn, ~p"/findings")

      live |> element("#verify-now") |> render_click()

      assert_enqueued(worker: VerifyAsset, args: %{asset_id: one.asset})
      assert_enqueued(worker: VerifyAsset, args: %{asset_id: other.asset})
      assert has_element?(live, "#unverified-checking", "Both are being checked now.")
      refute has_element?(live, "#verify-now")

      :ok = perform_job(VerifyAsset, %{asset_id: one.asset})
      _ = :sys.get_state(live.pid)

      assert has_element?(live, "#unverified-happened", "One file is past its interval.")
      refute has_element?(live, ~s|#unverified a[href^="/works/#{one.work}"]|)

      :ok = perform_job(VerifyAsset, %{asset_id: other.asset})
      _ = :sys.get_state(live.pid)

      refute has_element?(live, "#unverified")
      assert render(live) =~ "Nothing is outstanding."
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
      assert html =~ "Nothing is outstanding."
    end
  end

  # spec-03 §5.4: a mismatch is recorded and surfaced, and nothing overwrites or replaces
  # the file. Recovery is a person putting the backup copy back, so each file says where it
  # is kept, and a check asked for again says whether that worked.
  describe "spec-03 §5.4. Files a check found damaged" do
    test "a file whose bytes changed is listed with its holding and where it is kept",
         %{conn: conn} do
      changed = held!("A changed letter")
      {:ok, _} = Assets.record_verification(changed.asset, :mismatched)
      location = Pluteus.Repo.get!(Pluteus.Catalog.Asset, changed.asset).location

      {:ok, live, html} = live(conn, ~p"/findings")

      assert html =~ "One file a check found damaged."
      assert has_element?(live, "#damaged-mismatched-title", "Changed since it arrived")

      assert has_element?(
               live,
               "#damaged-mismatched-happened",
               "The bytes of one file no longer match what was recorded when it arrived."
             )

      assert has_element?(
               live,
               ~s|#damaged-file-#{changed.asset} a[href^="/works/#{changed.work}"]|,
               "A changed letter"
             )

      assert has_element?(live, "#damaged-file-#{changed.asset}", "Kept at #{location}")
      assert has_element?(live, "#damaged-mismatched dd", "Put the backup copy of each back")

      # Counted by the findings link on every surface, since damage is something to act on.
      assert has_element?(live, "#rail-findings", "1 finding")
      refute has_element?(live, "#unverified")
    end

    test "a file that could not be read is a card of its own", %{conn: conn} do
      gone = held!("A letter whose file is gone")
      location = Pluteus.Repo.get!(Pluteus.Catalog.Asset, gone.asset).location
      :ok = Pluteus.Storage.delete(location)
      {:ok, _} = Assets.verify(gone.asset)

      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, "#damaged-unreadable-title", "Could not be read")

      assert has_element?(
               live,
               "#damaged-unreadable-happened",
               "One file could not be read where it is kept."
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
               "It may have been rewritten by a program that kept its old time, or it may " <>
                 "be damaged."
             )

      assert has_element?(live, "#damaged-rewritten-remedy", "give it a new modification time")

      assert has_element?(
               live,
               "#damaged-file-#{in_library.asset}",
               "Kept at An Artist/An Album/01.flac in the library's music folder"
             )

      refute has_element?(live, "#damaged-file-#{in_library.asset}", "library:music:")

      live |> element("#check-again-rewritten") |> render_click()
      assert_enqueued(worker: VerifyAsset, args: %{asset_id: in_library.asset})
      refute_enqueued(worker: VerifyAsset, args: %{asset_id: owned.asset})
    end

    test "Check again asks for a check, and a file found intact leaves the card",
         %{conn: conn} do
      restored = held!("A restored letter")
      {:ok, _} = Assets.record_verification(restored.asset, :mismatched)

      # The damage was found before anybody asked for the check again. A queued job is
      # stamped with the database's `now()`, which inside the sandbox is when the test's
      # transaction began, so the mismatch is dated before that too.
      earlier = DateTime.add(DateTime.utc_now(), -3600, :second)

      Pluteus.Repo.update_all(
        from(v in Pluteus.Catalog.Verification, where: v.asset_id == ^restored.asset),
        set: [inserted_at: earlier, occurred_at: earlier]
      )

      {:ok, live, _html} = live(conn, ~p"/findings")

      live |> element("#check-again-mismatched") |> render_click()

      assert_enqueued(worker: VerifyAsset, args: %{asset_id: restored.asset})

      assert has_element?(
               live,
               "#damaged-mismatched-checking",
               "It is being checked now, and leaves this card once it is found intact."
             )

      refute has_element?(live, "#check-again-mismatched")

      :ok = perform_job(VerifyAsset, %{asset_id: restored.asset})
      _ = :sys.get_state(live.pid)

      refute has_element?(live, "#damaged-mismatched")
      assert render(live) =~ "Nothing is outstanding."
    end
  end

  describe "§5.2. Eight states, and no surface renders two of them alike" do
    test "every state is in the vocabulary, named and defined as §5.2 states it",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      named = Absence.established() ++ Absence.asserted()
      assert [_, _, _, _, _, _, _, _] = named

      for {_state, name, means} <- named do
        assert has_element?(live, "#findings-vocabulary dt", name)
        assert has_element?(live, "#findings-vocabulary dd", means)

        # A definition is what the state means, not its name said again.
        refute String.downcase(means) == String.downcase(name)
      end

      # Every state a surface may report is among them.
      for state <- Absence.states() do
        assert Enum.any?(named, &(elem(&1, 0) == state)), "#{state} is not in the vocabulary"
      end
    end

    test "the states are in §5.2's two groups, the catalogue's and a person's",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(
               live,
               "#findings-vocabulary h3",
               "Established by the catalogue and the derivation record"
             )

      assert has_element?(live, "#findings-vocabulary h3", "Asserted by a person")
      assert has_element?(live, "#findings-vocabulary dt", "Attempted, failed")
      assert has_element?(live, "#findings-vocabulary dt", "Sought, not found")
    end

    test "Held carries no marker, and every other state carries its own", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, "#vocabulary-held", "Held")
      refute has_element?(live, "#vocabulary-held svg")

      for {state, _name, _means} <- tl(Absence.established()) ++ Absence.asserted() do
        assert has_element?(live, "#vocabulary-#{state} svg")
      end
    end

    test "the rail says this is the findings surface", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, ~s|#rail-findings[aria-current="page"]|)
      assert has_element?(live, ~s|#top-bar-findings[aria-current="page"]|)
    end
  end

  # A holding with one file in storage, checked every ninety days and never checked yet.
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

  # A holding whose file arrived the given number of days ago.
  defp arrived!(%{asset: asset} = held, days) do
    {1, _} =
      Pluteus.Repo.update_all(
        from(a in Catalog.Asset, where: a.id == ^asset),
        set: [inserted_at: days_ago(DateTime.utc_now(), days)]
      )

    held
  end

  # A finding names what it is about, which the database holds it to: this one is about
  # bytes at a location, which is the subject a stray-byte finding carries.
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
