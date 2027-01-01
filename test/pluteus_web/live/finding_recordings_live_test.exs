defmodule PluteusWeb.FindingRecordingsLiveTest do
  @moduledoc "The damaged recordings: what plays of each, and what is done about them."

  use PluteusWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Pluteus.FindingFixtures
  import Pluteus.HeldTwiceFixtures, only: [album!: 1]
  import Pluteus.RecordingFixtures

  alias Pluteus.Actor
  alias Pluteus.Consumption
  alias Pluteus.Findings
  alias Pluteus.Findings.Recordings
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Library
  alias Pluteus.Lifecycle
  alias Pluteus.Operations
  alias Pluteus.Principals
  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Repo

  @short "recording_cut_short"
  @unwritten "recording_partly_unwritten"
  @misplaced "recording_sound_misplaced"
  @bay "music/Wren/Lantern Bay"

  setup %{conn: conn, actor: actor} do
    _system = Principals.system!()
    configured = Application.fetch_env!(:pluteus, Library)
    on_exit(fn -> Application.put_env(:pluteus, Library, configured) end)

    root = %{name: "music", path: "/nowhere/music", verification_interval_seconds: 86_400}
    Application.put_env(:pluteus, Library, Keyword.put(configured, :roots, [root]))

    subject = a_subject()

    conn =
      conn
      |> signed_in_as(subject)
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn, actor: actor.id, person: Principals.principal_for(issuer(), subject)}
  end

  describe "the heading" do
    test "counts what is open, what was never played and what was checked", context do
      written(context, fn ->
        album = album!("Lantern Bay")
        cut_short!(album, 1, "Tide", "#{@bay}/01.flac", {79_000, 579_000})
        misplaced!(album, 2, "Ebb", "#{@bay}/02.flac", 60_000)
        "music" |> lying!("Wren/03.flac") |> Ecto.Changeset.change(media_class: :audio) |> put!()
      end)

      live = opened!(context)

      assert has_element?(live, "h1", "Damaged recordings")
      assert page_title(live) =~ "Damaged recordings · Findings"
      assert has_element?(live, "#recordings-open", "2 open")
      assert has_element?(live, "#recordings-latest", "Latest found")
      assert has_element?(live, "#recordings-unplayed", "1 not yet played through")
      assert has_element?(live, "#recordings-checks", "No files checked")
      assert has_element?(live, "#recordings-trail-0[href='/findings']")
    end

    test "with nothing damaged says so, and offers nothing to play through", context do
      live = opened!(context)

      assert has_element?(live, "#recordings-open", "None open")
      assert has_element?(live, "#recordings-none", "None")
      refute has_element?(live, "#recordings-latest")
      refute has_element?(live, "#recordings-play-again")
      refute has_element?(live, "#recordings-again")
    end
  end

  describe "a recording that stops early" do
    test "says how much plays of how long, draws it, and leads to its finding", context do
      %{finding: finding} =
        written(context, fn ->
          damaged =
            cut_short!(album!("Lantern Bay"), 1, "Tide", "#{@bay}/01.flac", {79_000, 579_000})

          credited!(damaged.held.work, :artist, "The Wrens")
          damaged
        end)

      live = opened!(context)
      row = "#recording-#{finding.id}"

      assert has_element?(live, "##{@short}-heading", "Partial recording")
      assert has_element?(live, "##{@short}-said", "1 · needs a whole copy")
      assert has_element?(live, "#{row}-open", "Tide")
      assert has_element?(live, row, ~r/The Wrens\s*·\s*Lantern Bay/)
      assert has_element?(live, "#{row}-plays", "1:19 of 9:39")
      assert has_element?(live, "#{row}-bar span[style='width: 13.64%']")

      assert {:error, {:live_redirect, %{to: to}}} =
               live |> element("#{row}-open") |> render_click()

      assert to == "/findings/kinds/#{@short}?finding=#{finding.id}"
    end

    test "whose file states no length has no bar, and says so", context do
      finding =
        written(context, fn ->
          found!(
            @short,
            lying!("music", "Wren/Odd/01.flac"),
            %{"decoded_ms" => 79_000, "stated_ms" => nil},
            :play
          )
        end)

      live = opened!(context)
      row = "#recording-#{finding.id}"

      assert has_element?(live, "#{row}-plays", "1:19")
      assert has_element?(live, "#{row}-under", "Length unknown")
      refute has_element?(live, "#{row}-bar")
    end
  end

  test "a recording partly unwritten says where nothing was written", context do
    %{finding: finding} =
      written(context, fn ->
        partly_unwritten!(album!("Lantern Bay"), 1, "Tide", "#{@bay}/01.mp3", 14_000)
      end)

    live = opened!(context)
    row = "#recording-#{finding.id}"

    assert has_element?(live, "#{row}-plays", "0:14")
    assert has_element?(live, "#{row}-under", "67% empty at the end")
    refute has_element?(live, "#{row}-bar")
  end

  test "a recording whose sound starts in the wrong place plays nothing and is intact", context do
    %{finding: finding} =
      written(context, fn ->
        misplaced!(album!("Lantern Bay"), 1, "Tide", "#{@bay}/01.mp3", 200_000)
      end)

    live = opened!(context)
    row = "#recording-#{finding.id}"

    assert has_element?(live, "##{@misplaced}-said", "1 · needs a corrected copy")
    assert has_element?(live, "#{row}-plays", "Nothing")
    assert has_element?(live, "#{row}-under", "Sound intact · 3:20")
    refute has_element?(live, "#{row}-play")
  end

  describe "a folder of several" do
    test "is one row with its range, and opens to list them by how little plays", context do
      [most, least] =
        written(context, fn ->
          album = album!("Lantern Bay")

          for {number, plays} <- [{1, 30_000}, {2, 600}],
              do:
                cut_short!(album, number, "T#{number}", "#{@bay}/#{number}.flac", {plays, 60_000})
        end)

      live = opened!(context)
      folder = folder!(@short)

      assert has_element?(live, "#{folder}-name", "Lantern Bay")
      assert has_element?(live, folder, ~r/Wren\s*·\s*2 recordings/)
      assert has_element?(live, "#{folder}-plays", "1–50%")
      assert has_element?(live, "#{folder}-toggle[aria-expanded='false']")
      refute has_element?(live, "#recording-#{least.finding.id}")

      live |> element("#{folder}-toggle") |> render_click()

      assert has_element?(live, "#{folder}-toggle[aria-expanded='true']")
      html = render(live)
      assert at(html, "recording-#{least.finding.id}") < at(html, "recording-#{most.finding.id}")

      live |> element("#{folder}-toggle") |> render_click()
      refute has_element?(live, "#recording-#{least.finding.id}")
    end

    test "of unwritten and of misplaced recordings say what plays of them", context do
      written(context, fn ->
        album = album!("Lantern Bay")
        partly_unwritten!(album, 1, "T", "#{@bay}/1.mp3", 14_000)
        partly_unwritten!(album, 2, "T", "#{@bay}/2.mp3", 129_000)
        for n <- 3..4, do: misplaced!(album, n, "T", "#{@bay}/#{n}.mp3", 60_000)
      end)

      live = opened!(context)

      assert has_element?(live, "#{folder!(@unwritten)}-plays", "0:14–2:09")
      assert has_element?(live, "#{folder!(@misplaced)}-plays", "Nothing")
      assert has_element?(live, "#{folder!(@misplaced)}-under", "Sound intact")
    end

    test "past the most it lists leads to the rest", context do
      written(context, fn ->
        album = album!("Lantern Bay")
        for n <- 1..51, do: cut_short!(album, n, "T#{n}", "#{@bay}/#{n}.flac", {n, 60_000})
      end)

      live = opened!(context)
      folder = folder!(@short)
      live |> element("#{folder}-toggle") |> render_click()

      assert has_element?(live, "#{folder}-recordings", "50 of 51")
      assert has_element?(live, "#{folder}-all[href*='/findings/kinds/#{@short}?group=']")
    end
  end

  test "more folders than a card shows are shown on asking", context do
    written(context, fn ->
      album = album!("Lantern Bay")
      for n <- 1..21, do: cut_short!(album, n, "T#{n}", "music/W/#{n}/1.flac", {n, 60_000})
    end)

    live = opened!(context)
    assert has_element?(live, "##{@short}-list-shown", "20 of 21")

    live |> element("##{@short}-list-more") |> render_click()
    assert_patch(live, "/findings/recordings?#{@short}=40")
    assert has_element?(live, "#recordings", "T21")
    refute has_element?(live, "##{@short}-list-more")
  end

  test "an address asking for no number is refused", %{conn: conn} do
    assert_raise Plug.BadRequestError, fn ->
      live(conn, ~p"/findings/recordings?#{%{@short => "many"}}")
    end
  end

  describe "what is no longer held as it was" do
    test "is said, and is neither played nor played through again", context do
      [missing, recycled] =
        written(context, fn ->
          album = album!("Lantern Bay")
          missing = cut_short!(album, 1, "Tide", "music/W/1/1.flac", {1_000, 60_000})
          recycled = cut_short!(album, 2, "Ebb", "music/W/2/1.flac", {1_000, 60_000})
          gone!(missing.held.asset)
          {:ok, _} = Lifecycle.recycle(recycled.held.holding, context.actor)
          [missing, recycled]
        end)

      live = opened!(context)

      for {%{finding: %{id: id}}, said} <- [
            {missing, "Missing"},
            {recycled, "In the recycle bin"}
          ] do
        assert has_element?(live, "#recording-#{id}-standing", said)
        refute has_element?(live, "#recording-#{id}-play")
        refute has_element?(live, "#recording-#{id}-play-again")
        assert has_element?(live, "#recording-#{id}-set-aside")
      end

      live |> element("#recordings-play-again") |> render_click()
      render_async(live)
      assert has_element?(live, "#flash-error", "Not queued · 2 missing or in the recycle bin")
      refute has_element?(live, "#last-decided")
      assert has_element?(live, "#recordings-open", "2 open")
    end

    test "at all is said, and may be set aside", context do
      finding =
        written(context, fn ->
          Ingest.record_finding(%{
            stage: :play,
            kind: @short,
            permanent: false,
            location: "a6/89/recording",
            detail: %{"decoded_ms" => 1_000, "stated_ms" => 2_000}
          })
        end)

      live = opened!(context)
      assert has_element?(live, "#recording-#{finding.id}-open", "Unnamed recording")
      assert has_element?(live, "#recording-#{finding.id}-standing", "No longer held")
      assert has_element?(live, "#recording-#{finding.id}-set-aside")
      refute has_element?(live, "#recording-#{finding.id}-play-again")
    end

    test "or never placed is named by its file", context do
      finding =
        written(context, fn ->
          file = lying!("music", "Wren/Bay/01 Tide.flac")
          found!(@short, file, %{"decoded_ms" => 1_000, "stated_ms" => 2_000}, :play)
        end)

      live = opened!(context)
      assert has_element?(live, "#recording-#{finding.id}-open", "01 Tide.flac")
      assert has_element?(live, "#recording-#{finding.id}-standing", "Not placed")
      assert has_element?(live, "#recording-#{finding.id}", "music/Wren/Bay")
    end
  end

  describe "Play" do
    test "plays the damaged copy itself", %{person: person} = context do
      %{finding: finding, held: held} = one!(context)
      live = opened!(context)

      live |> element("#recording-#{finding.id}-play") |> render_click()

      queue = Consumption.play_queue(person.id)

      assert Enum.at(Enum.sort_by(queue.entries, & &1.position), queue.current_index).res_id ==
               held.manifestation
    end

    test "on a browser with no device says so", context do
      %{finding: finding} = one!(context)
      first = get(context.conn, ~p"/findings/recordings")

      Repo.update_all(from(c in DeviceCredential, where: is_nil(c.revoked_at)),
        set: [revoked_at: DateTime.utc_now(), revoked_by: context.person.id]
      )

      {:ok, live, _html} = first |> recycle() |> carried() |> live(~p"/findings/recordings")
      live |> element("#recording-#{finding.id}-play") |> render_click()

      assert has_element?(live, "#flash-error", "Not enrolled")
      assert Consumption.play_queue(context.person.id) == nil
    end
  end

  describe "Set aside" do
    test "a kind, a folder or one recording, by the person asking", context do
      %{person: person} = context

      {one, [first, second], other} =
        written(context, fn ->
          album = album!("Lantern Bay")
          one = cut_short!(album, 1, "Tide", "music/W/1/1.flac", {1_000, 60_000})
          pair = for n <- 2..3, do: cut_short!(album, n, "T", "#{@bay}/#{n}.flac", {n, 60_000})
          {one, pair, misplaced!(album, 4, "Ebb", "music/W/2/1.mp3", 60_000)}
        end)

      live = opened!(context)
      folder = folder!(@short)

      for {button, said, acted} <- [
            {"#recording-#{one.finding.id}-set-aside", "1 set aside", [one]},
            {"#{folder}-set-aside", "2 set aside", [first, second]},
            {"##{@misplaced}-set-aside", "1 set aside", [other]}
          ] do
        live |> element(button) |> render_click()
        render_async(live)
        assert has_element?(live, "#last-decided", said)
        assert has_element?(live, "#last-decided-open[href='/findings/set-aside']")

        for %{finding: finding} <- acted,
            do: assert(Repo.reload!(finding).set_aside_by == person.id)
      end

      assert has_element?(live, "#recordings-none")
    end

    test "and every button that sets aside or plays through waits until it is done", context do
      %{finding: finding} = one!(context)
      live = opened!(context)

      pending =
        live
        |> element("#recording-#{finding.id}-set-aside")
        |> render_click()
        |> LazyHTML.from_document()

      waiting =
        for button <- LazyHTML.query(pending, "#recordings button[disabled]"), do: id(button)

      assert Enum.sort(waiting) ==
               Enum.sort([
                 "recordings-play-again",
                 "#{@short}-set-aside",
                 "#{@short}-play-again",
                 "recording-#{finding.id}-set-aside",
                 "recording-#{finding.id}-play-again"
               ])

      render_async(live)
    end

    test "says when it was already done by someone else", context do
      %{finding: finding} = one!(context)
      live = opened!(context)
      1 = Findings.set_aside({:findings, [finding.id]}, context.actor)

      live |> element("##{@short}-set-aside") |> render_click()
      render_async(live)

      assert has_element?(live, "#flash-error", "Already decided")
      refute has_element?(live, "#last-decided")
      assert has_element?(live, "#recordings-none")
      assert Repo.reload!(finding).set_aside_by == context.actor
    end

    test "says how many of several were already done", context do
      [first, _second] =
        written(context, fn ->
          album = album!("Lantern Bay")
          for n <- 1..2, do: cut_short!(album, n, "T", "#{@bay}/#{n}.flac", {n, 60_000})
        end)

      live = opened!(context)
      1 = Findings.set_aside({:findings, [first.finding.id]}, context.actor)
      live |> element("##{@short}-set-aside") |> render_click()
      render_async(live)

      assert has_element?(live, "#last-decided", "1 set aside · 1 already decided")
    end
  end

  describe "spec-04 §9 Play through again" do
    test "asks for the recording to be played, by the person asking, and says it waits",
         context do
      %{person: person} = context
      %{finding: finding, held: held} = one!(context)
      live = opened!(context)

      live |> element("#recording-#{finding.id}-play-again") |> render_click()
      render_async(live)

      assert Repo.reload!(finding).cleared_by == person.id
      assert Repo.get!(Acquisition, held.asset).decoded_ms == nil
      assert has_element?(live, "#last-decided", "1 waiting to play through")
      assert has_element?(live, "#recordings-again-said", "1 waiting")
      assert has_element?(live, "#again-#{held.asset}-outcome", "Waiting")
      assert has_element?(live, "#recordings-none")
    end

    test "says how it went once it has been played", context do
      %{finding: finding, held: held} = one!(context)
      live = opened!(context)
      live |> element("#recording-#{finding.id}-play-again") |> render_click()
      render_async(live)

      Acquisition
      |> Repo.get!(held.asset)
      |> Acquisition.played_changeset(579_000)
      |> Repo.update!()

      :ok = Operations.announce_change()

      assert eventually(fn ->
               has_element?(live, "#again-#{held.asset}-outcome", "Plays to the end · 9:39")
             end)

      assert has_element?(live, "#recordings-again-said", "1 plays to the end")
    end

    @tag :capture_log
    test "that fails says why, and leaves the recording as it was", context do
      %{finding: finding} = one!(context)
      live = opened!(context)

      Repo.query!(
        "ALTER TABLE ingest_findings ADD CONSTRAINT never_cleared CHECK (cleared_at IS NULL)"
      )

      live |> element("#recording-#{finding.id}-play-again") |> render_click()
      render_async(live)

      assert has_element?(live, "#flash-error", ~r/Not queued · .*never_cleared/s)
      refute has_element?(live, "#last-decided")
      assert has_element?(live, "#recording-#{finding.id}")
      refute has_element?(live, "#recordings-pending")
      assert Repo.reload!(finding).cleared_at == nil
    end
  end

  defp one!(context) do
    written(context, fn ->
      cut_short!(album!("Lantern Bay"), 1, "Tide", "#{@bay}/01.flac", {79_000, 579_000})
    end)
  end

  defp opened!(%{conn: conn}) do
    {:ok, live, _html} = live(conn, ~p"/findings/recordings")
    live
  end

  defp folder!(kind) do
    %{key: key} = kind |> Recordings.folders() |> Enum.find(&(&1.count > 1))
    "#folder-#{kind}-#{key}"
  end

  defp written(%{actor: actor}, write) do
    made = Actor.as(actor, write)
    :ok = Actor.set("")
    made
  end

  defp carried(conn), do: Plug.Conn.put_req_header(conn, "accept", "text/html")

  defp put!(changeset), do: Repo.update!(changeset)

  defp gone!(asset) do
    Acquisition
    |> Repo.get!(asset)
    |> Acquisition.missing_changeset(DateTime.utc_now())
    |> Repo.update!()
  end

  defp id(element) do
    [id] = LazyHTML.attribute(element, "id")
    id
  end

  defp at(html, id) do
    {from, _length} = :binary.match(html, ~s|id="#{id}"|)
    from
  end

  defp eventually(true?, tries \\ 60) do
    cond do
      true?.() ->
        true

      tries == 0 ->
        false

      true ->
        Process.sleep(50)
        eventually(true?, tries - 1)
    end
  end
end
