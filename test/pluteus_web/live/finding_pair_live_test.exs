defmodule PluteusWeb.FindingPairLiveTest do
  @moduledoc "One pair that may be the same thing, seen side by side and decided."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Consumption
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.HeldTwiceFixtures
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Repo

  @days Lifecycle.window_days()
  @identified "ae1b47d5-5128-431c-9d30-e08fd90e0767"

  setup %{conn: conn, actor: actor} do
    subject = a_subject()

    conn =
      conn
      |> signed_in_as(subject)
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn, actor: actor.id, principal: Principals.admit(issuer(), subject).id}
  end

  describe "spec-10 §16.1. A pair is shown with what raised it" do
    setup :two_songs

    test "who proposed it, what may be the same, and both with a way to open each",
         %{conn: conn, pair: pair, studio: studio, live: live_song} do
      live = opened!(conn, pair)

      assert has_element?(live, "#pair-facts", "Proposed · No person")
      assert has_element?(live, "#pair-facts", "May be the same")
      assert has_element?(live, "#pair-facts", "2 recordings")
      assert has_element?(live, "#half-#{studio.holding}", "Iron Fist")
      assert has_element?(live, "#half-#{live_song.holding}", "Iron Fist (live)")
      assert has_element?(live, "#half-#{studio.holding}-name[href^='/works/#{studio.work}']")
      assert has_element?(live, "#half-#{studio.holding}-open", "Play")
      assert has_element?(live, "#pair-trail-0[href='/findings']", "Findings")
      assert has_element?(live, "#rail-findings-count", "1 to decide")
    end

    test "where it stands among the pairs, and Skip goes to the next",
         %{conn: conn, pair: pair, actor: actor} do
      other =
        Actor.as(actor, fn ->
          proposed!(song!("Slow Tide"), song!("Slow Tide (demo)"), actor)
        end)

      live = opened!(conn, pair)

      assert has_element?(live, "#pair-steps-said", "1 of 2 pairs")
      assert has_element?(live, "#pair-steps-previous[disabled]")
      assert has_element?(live, "#pair-steps-next[href='/findings/pairs/#{other.id}']")

      live |> element("#pair-skip") |> render_click()
      assert_patch(live, "/findings/pairs/#{other.id}")
      assert has_element?(live, "#pair-steps-said", "2 of 2 pairs")

      assert {:error, {:live_redirect, %{to: "/findings"}}} =
               live |> element("#pair-skip") |> render_click()
    end
  end

  describe "spec-10 §16.1. What is the same and what differs is said" do
    test "of two books, with what the files state", %{conn: conn} do
      one = book!("The Moon Garden", "books/Vale/garden.epub", size: 412_000, bytes: "one")
      other = book!("Moon Garden, The", "books/05.epub", size: 638_000, bytes: "two")

      for book <- [one, other] do
        :ok = Credits.record({:work, book.work}, :author, [{"Orla Vale", nil}])

        {:ok, _} =
          Catalog.create_nomen(%{
            res_id: book.manifestation,
            nomen_string: "9780000000002",
            scheme: "isbn",
            provenance: :automatic
          })
      end

      {:ok, _} = Addressing.record_extent(one.manifestation, :word, 59_412)
      {:ok, _} = Addressing.record_extent(other.manifestation, :word, 61_087)

      1 = Dedup.detect()
      [pair] = Repo.all(Candidate)
      :ok = Actor.set("")
      live = opened!(conn, pair)

      assert has_element?(live, "#pair-facts", "2 ebooks")
      assert has_element?(live, "#pair-facts", "Same ISBN")
      assert has_element?(live, "#pair-compared-said", "3 the same · 5 differ")

      for {row, said} <- [
            {"title", ["The Moon Garden", "Moon Garden, The", "Differs"]},
            {"author", ["Orla Vale", "Same"]},
            {"isbn", ["9780000000002", "Same"]},
            {"length", ["59,412 words", "61,087 words", "Differs"]},
            {"format", ["EPUB", "Same"]},
            {"size", ["412 kB", "638 kB", "Differs"]},
            {"folder", ["books/Vale", "Differs"]},
            {"file", ["garden.epub", "05.epub", "Differs"]}
          ],
          text <- said,
          at <- ["#compared-#{row}", "#compared-#{row}-narrow"] do
        assert has_element?(live, at, text), "#{at} does not say #{text}"
      end

      assert has_element?(
               live,
               "#half-#{one.manifestation}-open" <>
                 "[href='/works/#{one.work}/read?held=#{one.manifestation}']",
               "Read"
             )

      assert has_element?(
               live,
               "#level-#{pair.id}-same_holding-said",
               "#{isolated(Enum.at([one, other], if(pair.left_id == one.manifestation, do: 0, else: 1)).name)} is an edition, not a file"
             )
    end

    test "what only one states is neither the same nor different", %{conn: conn, actor: actor} do
      one = song!("Undertow")
      :ok = Credits.record({:work, one.work}, :artist, [{"Mira Vale", nil}])
      pair = proposed!(one, song!("Undertow (demo)"), actor)
      :ok = Actor.set("")
      live = opened!(conn, pair)

      assert has_element?(live, "#compared-artist", "Mira Vale")
      assert has_element?(live, "#compared-artist", "Not stated")
      assert has_element?(live, "#compared-artist", "One only")
      assert has_element?(live, "#pair-compared-said", "1 in one only")
    end

    test "a length measured of only one is not measured of the other, rather than not stated",
         %{conn: conn, actor: actor} do
      one = song!("Undertow")
      {:ok, _} = Addressing.record_extent(one.manifestation, :word, 412)
      pair = proposed!(one, song!("Undertow (demo)"), actor)
      :ok = Actor.set("")
      live = opened!(conn, pair)

      assert has_element?(live, "#compared-length", "412 words")
      assert has_element?(live, "#compared-length", "Not measured")
      assert has_element?(live, "#compared-length-narrow", "Not measured")
    end

    test "of a track of a release, with its album, its number and the year it was issued",
         %{conn: conn, actor: actor} do
      album = HeldTwiceFixtures.album!("Small Hours")

      track =
        HeldTwiceFixtures.track!(album, 3, "Harbour", "music/Small Hours/3.flac", bytes: "three")

      pair = proposed!(track, song!("Harbour (live)"), actor)
      :ok = Actor.set("")
      live = opened!(conn, pair)

      assert has_element?(live, "#half-#{track.holding}", "#{isolated("Small Hours")}, track 3")
      assert has_element?(live, "#compared-album", "Small Hours")
      assert has_element?(live, "#compared-track", "3")
    end

    test "a file that is missing is said, and is not offered to be played",
         %{conn: conn, actor: actor} do
      gone = held_song!("Undertow", missing_since: ~U[2026-11-07 12:00:00.000000Z])
      pair = proposed!(gone, song!("Undertow (demo)"), actor)
      :ok = Actor.set("")
      live = opened!(conn, pair)

      assert has_element?(live, "#compared-file", "Undertow.flac · Missing")
      assert has_element?(live, "#half-#{gone.holding}-open", "Open")
      refute has_element?(live, "button#half-#{gone.holding}-open")
    end

    test "of two records of one artist", %{conn: conn, actor: actor} do
      %{pair: pair} = two_artists(actor)
      live = opened!(conn, pair)

      assert has_element?(live, "#compared-name", "Coheed & Cambria")
      assert has_element?(live, "#compared-kind", "Same")
      assert has_element?(live, "#compared-credited_on", "1 release")
      assert has_element?(live, "#compared-musicbrainz_artist", @identified)
    end
  end

  describe "spec-03 §8.3. The levels are offered in the pair's own words" do
    setup :two_songs

    test "with nothing chosen, the first name kept, and what each would do",
         %{conn: conn, pair: pair} = context do
      {kept, other} = halves(pair, context)
      live = opened!(conn, pair)

      assert has_element?(live, "label[for=level-#{pair.id}-same_work]", "The same song")

      assert has_element?(
               live,
               "label[for=level-#{pair.id}-same_expression]",
               "The same recording"
             )

      assert has_element?(
               live,
               "#level-#{pair.id}-same_work-said",
               "Kept as two recordings. " <>
                 "From #{isolated(other.name)}, its own song goes to the recycle bin."
             )

      assert has_element?(live, "label[for=level-#{pair.id}-distinct]", "Not the same")
      assert has_element?(live, "#level-#{pair.id}-distinct-said", "Not raised again")
      assert has_element?(live, "#kept-#{pair.id}-#{kept.holding}[checked]")
      assert has_element?(live, "label[for=kept-#{pair.id}-#{kept.holding}]", kept.name)
      refute has_element?(live, "#deciding-#{pair.id} input[name=level][checked]")
      assert has_element?(live, "#decide-#{pair.id}[disabled]", "Decide")
      assert has_element?(live, "#decide-why-#{pair.id}", "Needs a choice")

      assert has_element?(
               live,
               "#deciding-#{pair.id}",
               "anything emptied stays #{@days} days in the recycle bin"
             )
    end

    test "of two scans a person holds to be one letter", %{conn: conn, actor: actor} do
      {one, pair} =
        Actor.as(actor, fn ->
          [one, other] =
            for name <- ["Letter", "Letter, again"] do
              HeldTwiceFixtures.held!(name, "scan", "scans/#{name}.jpg",
                bytes: name,
                media_class: :image,
                format: "fmt/43"
              )
            end

          {one, proposed!(one, other, actor)}
        end)

      live = opened!(conn, pair)

      assert has_element?(
               live,
               "label[for=level-#{pair.id}-same_work]",
               "The same thing, scanned twice"
             )

      assert has_element?(
               live,
               "#half-#{one.holding}-open[href='/works/#{one.work}/read?held=#{one.manifestation}']",
               "Read"
             )
    end

    test "a level the pair does not admit is disabled, with its reason",
         %{conn: conn, actor: actor, studio: studio} do
      again = Actor.as(actor, fn -> second_file!(studio, actor) end)
      live = opened!(conn, again)

      assert has_element?(live, "#level-#{again.id}-same_manifestation[disabled]")
      assert has_element?(live, "#level-#{again.id}-same_manifestation-said", "Already one track")
      refute has_element?(live, "#level-#{again.id}-same_holding[disabled]")
    end

    test "two of one name are told apart by which is first", %{conn: conn, actor: actor} do
      pair =
        Actor.as(actor, fn ->
          proposed!(song!("Undertow"), held_song!("Undertow", folder: "singles"), actor)
        end)

      live = opened!(conn, pair)

      assert has_element?(live, "#level-#{pair.id}-same_work-said", "From Second, its own song")
      choose(live, pair, %{"kept" => pair.right_id})
      assert has_element?(live, "#level-#{pair.id}-same_work-said", "From First, its own song")
      assert has_element?(live, "label[for=kept-#{pair.id}-#{pair.left_id}]", "First")
    end
  end

  describe "spec-10 §14.1. Whoever decides is named" do
    setup :two_songs

    test "by the person the principal is", %{pair: pair} do
      subject = a_subject()

      Actor.as(Principals.system!().id, fn ->
        {:ok, %{res: person}} = Catalog.create_named_res(:person, "Ada Lovelace")
        {:ok, principal} = Principals.create_principal(%{role: "member", person_id: person.id})
        {:ok, _bound} = Principals.bind_identity(principal.id, issuer(), subject)
      end)

      live = build_conn() |> signed_in_as(subject) |> on_a_surface() |> opened!(pair)

      assert has_element?(live, "#identity-rail-name", "Ada Lovelace")

      assert has_element?(
               live,
               "#deciding-#{pair.id}",
               "Recorded against #{isolated("Ada Lovelace")}"
             )
    end
  end

  describe "spec-03 §8.3. Deciding at the level and with the name a person chooses" do
    setup :two_songs

    test "records both against them, and the last pair returns to Findings saying so",
         %{conn: conn, pair: pair, principal: principal} = context do
      {first, second} = halves(pair, context)
      live = opened!(conn, pair)
      chosen = %{"level" => "same_work", "kept" => second.holding}
      choose(live, pair, chosen)

      assert has_element?(live, "#decide-#{pair.id}", "Decide: the same song")
      refute has_element?(live, "#decide-#{pair.id}[disabled]")
      decide(live, pair, chosen)

      {"/findings", flash} = assert_redirect(live)
      assert flash["info"] == "#{isolated(first.name)} · same song as #{isolated(second.name)}"

      assert %Candidate{decision: :same_work, decided_by: ^principal} =
               Repo.get!(Candidate, pair.id)

      assert {:live, _} = Lifecycle.state(second.work)
      assert {:recycled, _, _} = Lifecycle.state(first.work)
    end

    test "opens the next pair, saying what was decided and where to look",
         %{conn: conn, pair: pair, actor: actor} = context do
      {_first, second} = halves(pair, context)

      next =
        Actor.as(actor, fn ->
          proposed!(song!("Slow Tide"), song!("Slow Tide (demo)"), actor)
        end)

      live = opened!(conn, pair)
      decide(live, pair, %{"level" => "same_work", "kept" => second.holding})
      assert_patch(live, "/findings/pairs/#{next.id}")

      assert has_element?(live, "#last-decided", "· same song as")
      assert has_element?(live, "#shell-announcement", "· same song as")

      assert has_element?(
               live,
               "#last-decided-open[href='/works/#{second.work}']",
               "Open the song"
             )

      assert has_element?(live, "#pair-steps-said", "1 of 1 pair")
      assert has_element?(live, "#rail-findings-count", "1 to decide")
      refute has_element?(live, "#deciding-#{next.id} input[name=level][checked]")
    end

    test "not the same is recorded, and asked about no more", %{conn: conn, pair: pair} do
      live = opened!(conn, pair)
      choose(live, pair, %{"level" => "distinct"})

      assert has_element?(live, "#decide-#{pair.id}", "Decide: not the same")
      refute has_element?(live, "#kept-#{pair.id}-#{pair.left_id}")
      decide(live, pair, %{"level" => "distinct"})

      {"/findings", flash} = assert_redirect(live)
      assert flash["info"] =~ "· not the same"
      assert Repo.get!(Candidate, pair.id).decision == :distinct
      assert Dedup.undecided() == []
    end

    test "a level never offered raises rather than being decided", %{conn: conn, pair: pair} do
      live = opened!(conn, pair)
      Process.flag(:trap_exit, true)

      assert {{%ArgumentError{message: message}, _stack}, _call} =
               catch_exit(
                 render_submit(live, "decide", %{
                   "pair" => pair.id,
                   "level" => "same_shelf",
                   "kept" => pair.left_id
                 })
               )

      assert message =~ "not a level this surface offers"
      assert Repo.get!(Candidate, pair.id).decision == nil
    end

    test "one decided by somebody else meanwhile says so and shows their decision",
         %{conn: conn, pair: pair, actor: actor} do
      live = opened!(conn, pair)
      {:ok, _} = Actor.as(actor, fn -> Dedup.decide(pair.id, :distinct, actor) end)
      decide(live, pair, %{"level" => "same_work", "kept" => pair.left_id})

      assert has_element?(live, "#flash-error", "Already decided by someone else")
      assert has_element?(live, "#pair-facts", "Not the same")
      assert has_element?(live, "#level-#{pair.id}-distinct[checked]")
      refute has_element?(live, "#pair-steps")
      assert Repo.get!(Candidate, pair.id).decision == :distinct
    end
  end

  describe "spec-03 §8.3. Two records of one agent" do
    setup %{actor: actor}, do: two_artists(actor)

    test "say what deciding them moves, and who named each",
         %{conn: conn, pair: pair, named: named} do
      live = opened!(conn, pair)

      assert has_element?(live, "#pair-facts", "May be the same")
      assert has_element?(live, "#half-#{named}", "Coheed & Cambria")
      assert has_element?(live, "label[for=level-#{pair.id}-same_agent]", "The same artist")

      assert has_element?(
               live,
               "#level-#{pair.id}-same_agent-said",
               "Everything naming #{isolated("Coheed & Cambria")} moves to " <>
                 "#{isolated("Coheed and Cambria")}, and #{isolated("Coheed & Cambria")} goes " <>
                 "to the recycle bin."
             )

      assert has_element?(live, "label[for=kept-#{pair.id}-#{named}]", "From the files' tags")
      assert has_element?(live, "#decide-#{pair.id}", "Decide: the same artist")
    end

    test "keeps the chosen record and recycles the other",
         %{conn: conn, pair: pair, identified: identified, named: named} do
      live = opened!(conn, pair)
      decide(live, pair, %{"level" => "same_agent", "kept" => identified})

      {"/findings", flash} = assert_redirect(live)

      assert flash["info"] ==
               "#{isolated("Coheed & Cambria")} · same artist as #{isolated("Coheed and Cambria")}"

      assert Repo.get!(Candidate, pair.id).decision == :same_agent
      assert {:recycled, _res, _recycling} = Lifecycle.state(named)
    end

    test "can be not the same", %{conn: conn, pair: pair} do
      live = opened!(conn, pair)
      decide(live, pair, %{"level" => "distinct"})
      assert {"/findings", _flash} = assert_redirect(live)
      assert Repo.get!(Candidate, pair.id).decision == :distinct
    end

    test "one known only as an artist is not kept over a group, and the group still is",
         %{conn: conn, pair: pair, identified: identified, named: named, actor: actor} do
      {:ok, _} = Actor.as(actor, fn -> Catalog.narrow(identified, :collective_agent) end)
      live = opened!(conn, pair)
      assert has_element?(live, "#kept-#{pair.id}-#{identified}[checked]")

      choose(live, pair, %{"level" => "same_agent", "kept" => named})
      assert has_element?(live, "#decide-#{pair.id}[disabled]")

      assert has_element?(
               live,
               "#level-#{pair.id}-same_agent-said",
               "Needs #{isolated("Coheed and Cambria")}'s record and name kept"
             )

      choose(live, pair, %{"kept" => identified})
      assert has_element?(live, "#level-#{pair.id}-same_agent[checked]")
      refute has_element?(live, "#decide-#{pair.id}[disabled]")
    end

    test "a name the household gave is said to be the household's, on a record a source identifies",
         %{conn: conn, pair: pair, identified: identified, named: named, actor: actor} do
      {:ok, _} =
        Actor.as(actor, fn ->
          Catalog.name_for_household(identified, "Coheed and Cambria (band)", actor)
        end)

      live = opened!(conn, pair)
      assert has_element?(live, "label[for=kept-#{pair.id}-#{identified}]", "From the household")
      assert has_element?(live, "label[for=kept-#{pair.id}-#{named}]", "From the files' tags")
    end
  end

  describe "spec-03 §8.3. A decision already made is shown, and can be changed" do
    setup :two_songs

    test "with who made it and when", %{conn: conn, pair: pair, actor: actor} do
      {:ok, _} =
        Actor.as(actor, fn ->
          Dedup.decide(pair.id, :same_work, actor,
            kept: pair.left_id,
            now: ~U[2026-11-07 12:00:00.000000Z]
          )
        end)

      live = opened!(conn, pair)

      assert has_element?(live, "#pair-standing", "Decided")
      assert has_element?(live, "#pair-facts", "One song now")
      assert has_element?(live, "#pair-facts", "No person · 7 November 2026")
      assert has_element?(live, "#level-#{pair.id}-same_work[checked]")
      assert has_element?(live, "#level-#{pair.id}-distinct-said", "Separates the two again.")
      refute has_element?(live, "#pair-steps")
      refute has_element?(live, "#pair-skip")
    end

    test "to not the same, which brings the other back, and the page shows it",
         %{conn: conn, pair: pair, actor: actor} = context do
      {_kept, other} = halves(pair, context)

      {:ok, _} =
        Actor.as(actor, fn -> Dedup.decide(pair.id, :same_work, actor, kept: pair.left_id) end)

      assert {:recycled, _, _} = Lifecycle.state(other.work)
      live = opened!(conn, pair)
      decide(live, pair, %{"level" => "distinct"})

      assert has_element?(live, "#last-decided", "· not the same")
      assert has_element?(live, "#pair-facts", "Not the same")
      assert {:live, _} = Lifecycle.state(other.work)
    end

    test "from not the same to the same", %{conn: conn, pair: pair, actor: actor} do
      {:ok, _} = Actor.as(actor, fn -> Dedup.decide(pair.id, :distinct, actor) end)
      live = opened!(conn, pair)
      decide(live, pair, %{"level" => "same_expression", "kept" => pair.left_id})

      assert has_element?(live, "#last-decided", "· same recording as")
      assert Repo.get!(Candidate, pair.id).decision == :same_expression
    end

    test "of two agents, whose other record comes back", %{conn: conn, actor: actor} do
      %{pair: pair, identified: identified, named: named} =
        Actor.as(actor, fn -> two_artists(actor) end)

      {:ok, _} =
        Actor.as(actor, fn -> Dedup.decide(pair.id, :same_agent, actor, kept: identified) end)

      live = opened!(conn, pair)
      assert has_element?(live, "#pair-facts", "One artist now")
      assert has_element?(live, "#level-#{pair.id}-same_agent[checked]")
      decide(live, pair, %{"level" => "distinct"})

      assert has_element?(live, "#last-decided", "· not the same")
      assert {:live, _res} = Lifecycle.state(named)
    end

    test "after the recycle bin was emptied it is still shown",
         %{conn: conn, pair: pair, actor: actor} do
      long_ago = ~U[2026-01-01 00:00:00.000000Z]

      Actor.as(actor, fn ->
        {:ok, _} = Dedup.decide(pair.id, :same_work, actor, kept: pair.left_id, now: long_ago)
        [_purged] = Lifecycle.purge_expired()
      end)

      live = opened!(conn, pair)
      assert has_element?(live, "#pair-facts", "One song now")
      assert has_element?(live, "#pair-decision", "The same song")
      assert has_element?(live, "#pair-decision", "Emptied from the recycle bin")
      refute has_element?(live, "#deciding-#{pair.id}")
    end

    test "once a half is emptied from the recycle bin there is no pair to show",
         %{conn: conn, pair: pair, actor: actor} do
      long_ago = ~U[2026-01-01 00:00:00.000000Z]

      Actor.as(actor, fn ->
        {:ok, _} = Dedup.decide(pair.id, :same_holding, actor, kept: pair.left_id, now: long_ago)
        Lifecycle.purge_expired()
      end)

      assert {:error, {:live_redirect, %{to: "/findings", flash: %{"info" => "No longer held"}}}} =
               live(conn, ~p"/findings/pairs/#{pair.id}")
    end

    test "changed by somebody else meanwhile, says so and shows their decision",
         %{conn: conn, pair: pair, actor: actor} do
      {:ok, _} =
        Actor.as(actor, fn -> Dedup.decide(pair.id, :same_work, actor, kept: pair.left_id) end)

      live = opened!(conn, pair)
      {:ok, _} = Actor.as(actor, fn -> Dedup.redecide(pair.id, :distinct, actor) end)
      decide(live, pair, %{"level" => "same_expression", "kept" => pair.left_id})

      assert has_element?(live, "#flash-error", "Already decided by someone else")
      assert has_element?(live, "#pair-facts", "Not the same")
      assert Repo.get!(Candidate, pair.id).decision == :distinct
    end
  end

  describe "spec-08 §8.3. Play plays the half it stands on" do
    setup :two_songs

    test "that copy and no other", %{conn: conn, pair: pair, principal: principal} = context do
      live = opened!(conn, pair)

      for song <- [context.live, context.studio] do
        live |> element("#half-#{song.holding}-open") |> render_click()
        assert [%{res_id: playing}] = Consumption.play_queue(principal).entries
        assert playing == song.manifestation
      end

      refute has_element?(live, "#flash-error")
    end

    test "nothing the page does not show", %{conn: conn, pair: pair, principal: principal} do
      live = opened!(conn, pair)
      render_click(live, "play", %{"copy" => song_elsewhere!()})

      assert has_element?(live, "#flash-error", "No longer held")
      assert Consumption.play_queue(principal) == nil
    end

    defp song_elsewhere!, do: Ecto.UUID.generate()
  end

  describe "spec-10 §14.1. A decision already made keeps the name it kept" do
    setup :two_songs

    test "which is the one chosen when it opens", %{conn: conn, pair: pair, actor: actor} do
      for level <- [:same_work, :same_expression, :same_manifestation, :same_holding] do
        {:ok, _} =
          Actor.as(actor, fn ->
            decided_at!(pair, level, actor)
          end)

        live = opened!(conn, pair)

        assert has_element?(live, "#kept-#{pair.id}-#{pair.right_id}[checked]"),
               "#{level} forgot which name it kept"
      end
    end

    defp decided_at!(pair, level, actor) do
      case Repo.get!(Candidate, pair.id).decision do
        nil -> Dedup.decide(pair.id, level, actor, kept: pair.right_id)
        _made -> Dedup.redecide(pair.id, level, actor, kept: pair.right_id)
      end
    end
  end

  describe "spec-10 §16.1. Any pair linked to opens" do
    test "of identical bytes, which no list of pairs holds, and is decided where it is",
         %{conn: conn} do
      one = HeldTwiceFixtures.held!("Lantern Bay", "film", "films/a/a.mkv", bytes: "film")
      _ = HeldTwiceFixtures.held!("Lantern Cove", "film", "films/b/b.mkv", bytes: "film")
      1 = Dedup.detect()
      [pair] = Repo.all(Candidate)
      :ok = Actor.set("")
      live = opened!(conn, pair)

      assert has_element?(live, "#pair-facts", "Same bytes")
      refute has_element?(live, "#pair-steps")
      refute has_element?(live, "#pair-skip")
      assert has_element?(live, "#half-#{one.holding}-open[target=_blank]", "Play")
      decide(live, pair, %{"level" => "same_work", "kept" => pair.left_id})

      assert has_element?(live, "#last-decided", "· same film as")
      assert has_element?(live, "#pair-facts", "One film now")
    end

    test "and one that is no pair returns to Findings", %{conn: conn} do
      :ok = Actor.set("")

      for id <- [Ecto.UUID.generate(), "nothing"] do
        assert {:error, {:live_redirect, %{to: "/findings", flash: flash}}} =
                 live(conn, ~p"/findings/pairs/#{id}")

        assert flash["info"] == "Pair not found"
      end
    end

    test "nor is a place a photograph may have been taken at",
         %{conn: conn, actor: actor} do
      photograph =
        HeldTwiceFixtures.held!("Pier", "photograph", "photos/a.jpg",
          bytes: "a",
          media_class: :image,
          format: "fmt/43"
        )

      {:ok, %{res: place}} = Catalog.create_named_res(:place, "Harbour")
      [left, right] = Enum.sort([photograph.work, place.id])

      pair =
        Repo.insert!(%Candidate{
          left_id: left,
          right_id: right,
          signal: :member,
          raised_by: actor,
          detected_at: DateTime.utc_now()
        })

      :ok = Actor.set("")

      assert {:error, {:live_redirect, %{to: "/findings"}}} =
               live(conn, ~p"/findings/pairs/#{pair.id}")
    end
  end

  defp two_songs(%{actor: actor}) do
    studio = song!("Iron Fist")
    live = song!("Iron Fist (live)")
    pair = proposed!(studio, live, actor)
    :ok = Actor.set("")

    %{studio: studio, live: live, pair: pair}
  end

  defp two_artists(actor) do
    identified =
      credited("In Keeping Secrets of Silent Earth: 3", "Coheed and Cambria", @identified)

    named = credited("Good Apollo", "Coheed & Cambria", nil)
    {:ok, pair} = Dedup.propose(identified, named, actor)
    :ok = Actor.set("")

    %{identified: identified, named: named, pair: pair}
  end

  defp song!(title), do: held_song!(title, [])

  defp held_song!(title, opts) do
    {folder, opts} = Keyword.pop(opts, :folder, "albums")
    opts = [bytes: Ecto.UUID.generate(), media_class: :audio, format: "fmt/279"] ++ opts

    title
    |> HeldTwiceFixtures.held!("music_recording", "music/#{folder}/#{title}.flac", opts)
    |> Map.put(:name, title)
  end

  defp second_file!(song, actor) do
    {:ok, %{digital_item: copy}} =
      Catalog.create_digital_item(song.manifestation, "#{song.name}, again")

    {:ok, pair} = Dedup.propose(song.holding, copy.id, actor)
    pair
  end

  defp book!(title, path, opts) do
    title
    |> HeldTwiceFixtures.held!("ebook", path, [media_class: :text, format: "fmt/483"] ++ opts)
    |> Map.put(:name, title)
  end

  defp credited(title, name, musicbrainz_id) do
    {:ok, %{work: work}} = Catalog.create_work(%{nomen_string: title, provenance: :automatic})
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "album", :automatic)
    :ok = Credits.record({:work, work.id}, :artist, [{name, musicbrainz_id}])

    Credits.artist_for(name, musicbrainz_id).id
  end

  defp proposed!(one, other, actor) do
    {:ok, pair} = Dedup.propose(one.holding, other.holding, actor)
    pair
  end

  defp halves(pair, context) do
    by_holding = Map.new([context.studio, context.live], &{&1.holding, &1})
    {Map.fetch!(by_holding, pair.left_id), Map.fetch!(by_holding, pair.right_id)}
  end

  defp opened!(conn, pair) do
    {:ok, live, _html} = live(conn, ~p"/findings/pairs/#{pair.id}")
    live
  end

  defp choose(live, pair, params),
    do: live |> element("#deciding-#{pair.id}") |> render_change(Map.put(params, "pair", pair.id))

  defp decide(live, pair, params),
    do: live |> element("#deciding-#{pair.id}") |> render_submit(Map.put(params, "pair", pair.id))
end
