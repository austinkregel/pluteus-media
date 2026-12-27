defmodule PluteusWeb.TransportTest do
  @moduledoc "The persistent transport as a person meets it: the bar, its controls, the queue and the offer."

  use PluteusWeb.ConnCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Grouping
  alias Pluteus.Consumption
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Preferences
  alias Pluteus.Principals
  alias Pluteus.Repo

  setup %{conn: conn} do
    subject = a_subject()

    %{conn: conn |> signed_in_as(subject) |> on_a_surface(), subject: subject}
  end

  describe "A.9.3, §5.3. The bar names itself and says what it is playing" do
    test "the controls are a toolbar, which is what carries the name", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(
               player(live),
               ~s|#transport-controls[role="toolbar"][aria-label="Transport"]|
             )
    end

    test "§5.3 A.2.6 the kind is said in words and not only by a glyph and a hue", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      bar = live |> player() |> element("#transport") |> render()

      assert bar =~ "Recording"
      refute bar =~ "Recordings"
    end
  end

  describe "A.9.3. A playback failure is said, and it is the one notice that interrupts" do
    test "a browser refusing to start says so on the page, as an alert", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      render_hook(element(player(live), "#transport"), "transport-refused", %{
        "cause" => "NotAllowedError",
        "why" => "NotAllowedError: play() can only be initiated by a user gesture"
      })

      assert has_element?(player(live), ~s|[role="alert"]|, "Autoplay blocked")
      refute render(player(live)) =~ "NotAllowedError"
    end

    test "a refusal the browser names in no listed way is said as the browser said it",
         %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      render_hook(element(player(live), "#transport"), "transport-refused", %{
        "cause" => "SecurityError",
        "why" => "SecurityError: The operation is insecure."
      })

      assert has_element?(
               player(live),
               ~s|[role="alert"]|,
               "Not started · SecurityError: The operation is insecure."
             )
    end

    test "an entry gone from the queue is said politely", %{conn: conn, subject: subject} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(player(live), ~s|button[phx-click="transport-next"]:not([disabled])|)

      principal = Principals.principal_for(issuer(), subject)
      queue = Consumption.play_queue(principal.id)
      [first | _rest] = Enum.sort_by(queue.entries, & &1.position)

      {:ok, _queue} =
        Consumption.save_play_queue(
          principal.id,
          [%{res_id: first.res_id, queued_from: first.queued_from}],
          0,
          0,
          queue.changed_by_device_id
        )

      live |> player() |> element(~s|button[phx-click="transport-next"]|) |> render_click()

      assert has_element?(
               player(live),
               ~s|[role="status"]|,
               "No longer in the queue"
             )

      refute has_element?(player(live), ~s|[role="alert"]|)
    end
  end

  describe "A.8.3. Mute says it is pressed by its glyph, which forced colours keeps" do
    test "both glyphs are drawn, and aria-pressed decides which shows", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(player(live), ~s|#transport-mute[class~="group"][aria-pressed="false"]|)

      sounding =
        live
        |> player()
        |> element(~s|#transport-mute svg[class~="group-aria-pressed:hidden"]|)
        |> render()

      muted =
        live
        |> player()
        |> element(~s|#transport-mute svg[class~="hidden"][class~="group-aria-pressed:block"]|)
        |> render()

      assert sounding =~ drawing("hero-speaker-wave-mini")
      assert muted =~ drawing("hero-speaker-x-mark-mini")
    end
  end

  describe "A row and the bar say who a holding is by" do
    test "the artist leads the second line, and the kind follows it", %{conn: conn} do
      %{release: release} = a_credited_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")

      assert render(live) =~ "#{isolated("Miles Davis")} · Release"

      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert live |> player() |> element("#transport") |> render() =~
               "#{isolated("Miles Davis")} · "
    end

    test "a holding crediting nobody says what it is and no more", %{conn: conn} do
      a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")

      assert render(live) =~ "Release · 2 tracks"
    end
  end

  describe "§13.1. Reporting a position advances the queue and moves nothing" do
    test "the queue carries where it reached, so a reload starts there",
         %{conn: conn, subject: subject} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      reported(live, 1_500)

      principal = Principals.principal_for(issuer(), subject)

      assert Consumption.play_queue(principal.id).position_ms == 1_500
    end

    test "a report changes nothing the element is told", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      before = live |> player() |> element("#transport-medium") |> render()
      reported(live, 1_500)

      assert live |> player() |> element("#transport-medium") |> render() == before,
             "a position report changed what the element is told, so it would seek"
    end

    test "pausing renders the bar again without moving the element", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      moved = moved(live)
      live |> player() |> element("#transport-play") |> render_click()

      assert has_element?(player(live), ~s|#transport-medium[data-playing="false"]|)
      assert moved(live) == moved
    end

    test "§12.3 music is offered no speed and is played as recorded", %{
      conn: conn,
      subject: subject
    } do
      %{release: release} = a_release(conn)

      {:ok, _first, _html} = live(conn, ~p"/everything?category=album")
      principal = Principals.principal_for(issuer(), subject)
      {:ok, _held} = Preferences.set(principal.id, "playback_speed", "1.5")

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      refute has_element?(player(live), "#transport-speed")
      assert has_element?(player(live), ~s|#transport-medium[data-speed="1"]|)
    end

    test "taking up another entry moves the element", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      moved = moved(live)
      live |> player() |> element("#transport-next") |> render_click()

      assert moved(live) > moved
    end
  end

  describe "Narrowing keeps what is playing" do
    test "a facet is a patch, so the page is not loaded again", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      before = live |> player() |> element("#transport-medium") |> render()

      render_patch(live, ~p"/everything?category=album,music_recording")

      assert live |> player() |> element("#transport-medium") |> render() == before,
             "narrowing changed what the element is told, so it would reload"

      assert has_element?(player(live), ~s|#transport-medium|)
    end

    test "every link that narrows carries a patch rather than a load", %{conn: conn} do
      a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything")

      for narrowing <- ~w(category) do
        assert has_element?(
                 live,
                 ~s|a[data-phx-link="patch"][href*="#{narrowing}="]|
               ),
               "the #{narrowing} facet loads the page rather than patching it"
      end
    end

    test "a chip removing a narrowing patches too", %{conn: conn} do
      a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")

      live |> element("button#narrowed-category-album") |> render_click()
      assert_patch(live, "/everything")
    end

    test "opening a holding is a navigation, so it keeps playing", %{conn: conn} do
      a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")

      assert has_element?(live, ~s|a[data-phx-link="redirect"][href^="/works/"]|)
      refute has_element?(live, ~s|a[href^="/works/"]:not([data-phx-link])|)
    end
  end

  describe "§12.3. Nothing current means no transport" do
    test "the bar is absent before anything is played", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/everything")

      refute has_element?(player(live), "#transport")
    end
  end

  describe "§12.3. Every control states the action it will perform" do
    test "playing a holding draws the bar, named, with a pause control", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")

      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(player(live), "#transport")
      assert has_element?(player(live), ~s|button[aria-label="Pause"]|)
      refute has_element?(player(live), ~s|button[aria-label="Play"][phx-click="transport-play"]|)
    end

    test "pausing it offers to play again", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")

      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()
      live |> player() |> element(~s|button[aria-label="Pause"]|) |> render_click()

      assert has_element?(player(live), ~s|button[aria-label="Play"][phx-click="transport-play"]|)
    end
  end

  describe "§12.3. The position slider carries both granularities and a spoken value" do
    test "it states its bounds, its step and what the value means", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      slider = live |> player() |> element("#transport-position") |> render()

      assert slider =~ ~s|min="0"|
      assert slider =~ ~s|step="10000"|

      assert slider =~ "aria-valuetext"
      assert slider =~ ~s|aria-valuetext="0 seconds of |
    end

    test "the slider is named for what it runs over", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(player(live), ~s|label[for="transport-position"]|, "Position")
    end

    test "spec-01 §8.4 a holding carried by its own file states its recorded length", %{
      conn: conn
    } do
      recording = a_recording(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{recording}"]|) |> render_click()

      slider = live |> player() |> element("#transport-position") |> render()

      refute slider =~ "disabled"
      assert slider =~ ~s|max="2000"|
      assert slider =~ "0 seconds of 2 seconds"
    end

    test "§17.3 every control that acts on the element is bound to it", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      bar = live |> player() |> element("#transport") |> render()

      for acted_on <- ~w(transport-position transport-back transport-forward
                         transport-volume transport-mute) do
        assert bar =~ ~s|id="#{acted_on}"|
      end

      assert bar =~ ~s|phx-hook="MediaSession"|
      assert bar =~ ~s|data-back="10000"|
      assert bar =~ ~s|data-forward="30000"|
    end

    test "§17.5 A.8.7 seeking back and forward are controls of their own, each naming its interval",
         %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(player(live), ~s|button[aria-label="Back 10 seconds"]|)
      assert has_element?(player(live), ~s|button[aria-label="Forward 30 seconds"]|)
    end

    test "A.9.3 A.9.4 the seek pair are in the toolbar and the sliders are not", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(player(live), ~s|[role="toolbar"] #transport-back|)
      assert has_element?(player(live), ~s|[role="toolbar"] #transport-forward|)
      refute has_element?(player(live), ~s|[role="toolbar"] input[type="range"]|)
    end

    test "§12.3 the slider is not inside the live region", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(player(live), "#transport-position")
      refute has_element?(live, "#shell-announcement #transport-position")
    end
  end

  describe "criterion 40. A track of a one-file release plays as a region of it" do
    test "both tracks name one file and differ only in where they begin and end",
         %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      first = live |> player() |> element("#transport-medium") |> render()

      live |> player() |> element(~s|button[phx-click="transport-next"]|) |> render_click()

      second = live |> player() |> element("#transport-medium") |> render()

      assert first =~ ~s|data-from="0"|
      assert first =~ ~s|data-to="3000"|
      assert second =~ ~s|data-from="3000"|
      assert second =~ ~s|data-to="6000"|

      assert asset_of(first) == asset_of(second),
             "the two tracks were served as two streams rather than one region each"
    end
  end

  describe "§12.3. The queue is the principal's own, and jumping to an entry moves it" do
    test "it lists every entry and says which is current", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()
      live |> player() |> element(~s|button[phx-click="transport-queue"]|) |> render_click()

      queue = live |> player() |> element("#transport-queue") |> render()

      assert queue =~ "So What"
      assert queue =~ "Freddie Freeloader"
      assert has_element?(player(live), ~s|#transport-queue button[aria-current="true"]|)
    end

    test "the control names how many entries it holds, one as one", %{conn: conn} do
      %{release: release} = a_release(conn)
      recording = a_recording(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(
               player(live),
               ~s|#transport-queue-toggle[aria-label="Queue, 2 entries"]|
             )

      live |> element(~s|button[phx-value-res="#{recording}"]|) |> render_click()

      assert has_element?(
               player(live),
               ~s|#transport-queue-toggle[aria-label="Queue, 1 entry"]|
             )
    end

    test "jumping to an entry makes it the one playing", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()
      live |> player() |> element(~s|button[phx-click="transport-queue"]|) |> render_click()

      live |> player() |> element(~s|button[phx-value-index="1"]|) |> render_click()

      assert live |> player() |> element("#transport-medium") |> render() =~ ~s|data-from="3000"|
    end

    test "the first entry cannot be gone back from and the last cannot be gone on from",
         %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      assert has_element?(player(live), ~s|button[phx-click="transport-previous"][disabled]|)
      refute has_element?(player(live), ~s|button[phx-click="transport-next"][disabled]|)

      live |> player() |> element(~s|button[phx-click="transport-next"]|) |> render_click()

      assert has_element?(player(live), ~s|button[phx-click="transport-next"][disabled]|)
      refute has_element?(player(live), ~s|button[phx-click="transport-previous"][disabled]|)
    end
  end

  describe "§12.4. At the end the next member is offered, and nothing begins unasked" do
    test "the offer names what is next and how long it has", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      finished(live)

      offer = live |> player() |> element("#transport-offer") |> render()

      assert offer =~ "Freddie Freeloader"
      assert offer =~ "10 seconds"
      assert has_element?(player(live), ~s|button[phx-click="transport-offer-cancel"]|)
    end

    test "§17.8 under reduced motion the offer waits to be taken", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      finished(live, true)

      offer = live |> player() |> element("#transport-offer") |> render()

      assert offer =~ "Freddie Freeloader"
      refute offer =~ "second"
      assert has_element?(player(live), "#transport-offer-take")
    end

    test "the offer leaves it paused, so audio does not begin unasked", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      finished(live)

      assert has_element?(player(live), ~s|button[aria-label="Play"][phx-click="transport-play"]|)
    end

    test "taking the offer is the person asking, so that one plays", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      finished(live)
      live |> player() |> element(~s|button[phx-click="transport-offer-take"]|) |> render_click()

      refute has_element?(player(live), "#transport-offer")
      assert has_element?(player(live), ~s|button[aria-label="Pause"]|)
      assert live |> player() |> element("#transport-medium") |> render() =~ ~s|data-from="3000"|
    end

    test "cancelling it withdraws the offer and moves nothing", %{conn: conn} do
      %{release: release} = a_release(conn)

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      finished(live)

      live
      |> player()
      |> element(~s|button[phx-click="transport-offer-cancel"]|)
      |> render_click()

      refute has_element?(player(live), "#transport-offer")
      assert live |> player() |> element("#transport-medium") |> render() =~ ~s|data-from="0"|
    end

    test "§12.4 a principal who turned the offer off is not offered one",
         %{conn: conn, subject: subject} do
      %{release: release} = a_release(conn)

      {:ok, _live, _html} = live(conn, ~p"/everything")
      principal = Principals.principal_for(issuer(), subject)

      {:ok, _} = Preferences.set(principal.id, "next_member_offer", "off")

      {:ok, live, _html} = live(conn, ~p"/everything?category=album")
      live |> element(~s|button[phx-value-res="#{release}"]|) |> render_click()

      finished(live)

      refute has_element?(player(live), "#transport-offer")
    end
  end

  defp player(live), do: find_live_child(live, "transport-live")

  defp drawing(name) do
    rendered = render_component(&PluteusWeb.Icon.icon/1, name: name)
    [_whole, path] = Regex.run(~r/ d="([^"]+)"/, rendered)

    path
  end

  defp moved(live) do
    rendered = live |> player() |> element("#transport-medium") |> render()
    [_whole, count] = Regex.run(~r/data-moved="(\d+)"/, rendered)

    String.to_integer(count)
  end

  defp finished(live, still? \\ false) do
    res = live |> player() |> element("#transport-medium") |> render() |> res_of()

    render_hook(element(player(live), "#transport"), "transport-finished", %{
      "res" => res,
      "still" => still?
    })
  end

  defp reported(live, position_ms) do
    res = live |> player() |> element("#transport-medium") |> render() |> res_of()

    render_hook(element(player(live), "#transport"), "transport-position", %{
      "res" => res,
      "position_ms" => position_ms
    })
  end

  defp res_of(html) do
    [_whole, res] = Regex.run(~r/data-res="([^"]+)"/, html)

    res
  end

  defp asset_of(html) do
    [_whole, asset] = Regex.run(~r|/assets/([^/]+)/content|, html)

    asset
  end

  defp a_credited_release(_conn) do
    inbox = inbox!()
    prefix = unique_prefix()

    tags = %{"album" => "Kind of Blue", "album_artist" => "Miles Davis"}

    placed =
      ingest!(inbox, %{
        "#{prefix}/01 So What.flac" =>
          media!(:flac, duration: 2, tags: Map.put(tags, "title", "So What")),
        "#{prefix}/02 Freddie.flac" =>
          media!(:flac, duration: 2, tags: Map.put(tags, "title", "Freddie"))
      })

    track =
      placed
      |> hd()
      |> then(&Repo.get!(DigitalItem, &1.digital_item_id).manifestation_id)
      |> work_of()

    %{release: Grouping.grouping_of(track)}
  end

  defp a_recording(_conn) do
    inbox = inbox!()
    prefix = unique_prefix()

    [placed] =
      ingest!(inbox, %{
        "#{prefix}/alone.flac" => media!(:flac, duration: 2, tags: %{"title" => "Blue in Green"})
      })

    track =
      placed.digital_item_id
      |> then(&Repo.get!(DigitalItem, &1).manifestation_id)
      |> work_of()

    Grouping.grouping_of(track)
  end

  defp a_release(_conn) do
    inbox = inbox!()
    prefix = unique_prefix()

    placed =
      ingest!(inbox, %{
        "#{prefix}/album.flac" => media!(:flac, duration: 6),
        "#{prefix}/album.cue" => """
        TITLE "Kind of Blue"
        PERFORMER "Miles Davis"
        FILE "album.flac" WAVE
          TRACK 01 AUDIO
            TITLE "So What"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Freddie Freeloader"
            INDEX 01 00:03:00
        """
      })

    album = Enum.find(placed, &(&1.media_class == :audio))
    release = Repo.get!(DigitalItem, album.digital_item_id).manifestation_id

    [%{part_id: medium}] = Catalog.parts_of(release)
    parts = Catalog.parts_of(medium)

    %{
      release: work_of(release),
      tracks: Enum.map(parts, &work_of(&1.part_id))
    }
  end

  defp work_of(manifestation_id) do
    [expression | _rest] = Catalog.expressions_in(manifestation_id)

    expression.work_id
  end

  defp ingest!(inbox, files) do
    for {path, bytes} <- files, do: drop!(inbox, path, bytes)

    ids = inbox |> acquire_settled!() |> acquired()

    place_all!(inbox)
    Normalize.normalize_due()

    ids |> Enum.map(&Ingest.get_acquisition!/1) |> Enum.sort_by(& &1.inbox_path)
  end
end
