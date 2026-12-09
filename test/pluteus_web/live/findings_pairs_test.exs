defmodule PluteusWeb.FindingsPairsTest do
  @moduledoc """
  A pair of holdings nobody has decided is a card on the findings surface, decided there at
  the level a person chooses, keeping the name they choose ([spec-10] §16.1, spec-03 §8.3).

  Each level is said in the words of what the two are and described by what deciding it
  would do, and a level the pair does not admit is refused with its reason, so the
  assertions are about those words as much as about the decision recorded.
  """

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Repo

  setup %{conn: conn} do
    {:ok, member} = Principals.create_principal(%{role: "member"})

    studio = song!("Iron Fist")
    live = song!("Iron Fist (live)")
    {:ok, pair} = Dedup.propose(studio.holding, live.holding, member.id)

    # The sandbox attributes the setup's writes to a member, on the connection the page
    # shares. A deployed page has no such actor, so it is cleared here: every write the
    # page makes is then refused unless the page itself attributes it.
    :ok = Pluteus.Actor.set("")

    %{
      conn:
        conn
        |> through_proxy(a_subject())
        |> on_a_surface()
        |> Plug.Conn.put_req_header("accept", "text/html"),
      member: member,
      studio: studio,
      live: live,
      pair: pair
    }
  end

  defp song!(title) do
    {:ok, %{work: work, manifestation: manifestation}} = Catalog.create_work(title)

    {:ok, _} =
      Catalog.categorize(work.id, Place.category_scheme(), "music_recording", :automatic)

    {:ok, %{digital_item: holding}} = Catalog.create_digital_item(manifestation.id, title)

    %{work: work.id, manifestation: manifestation.id, holding: holding.id}
  end

  # The pair is stored in identifier order, so which half is offered first is read back
  # rather than assumed from the order the songs were made in.
  defp halves(pair, context) do
    by_holding = Map.new([context.studio, context.live], &{&1.holding, &1})

    {Map.fetch!(by_holding, pair.left_id), Map.fetch!(by_holding, pair.right_id)}
  end

  defp deciding(live, pair), do: element(live, "#deciding-#{pair.id}")

  describe "§16.1. A pair nobody has decided is a card" do
    test "saying who proposed it, what may be the same, and counted by the findings link",
         %{conn: conn, pair: pair} do
      {:ok, live, html} = live(conn, ~p"/findings")

      assert has_element?(live, "#pair-#{pair.id}", "Needs a decision")

      assert has_element?(
               live,
               "#pair-#{pair.id}",
               "Proposed by a principal with no person of its own"
             )

      assert has_element?(live, "#pair-#{pair.id}", "may be the same.")
      assert has_element?(live, "#pair-#{pair.id}-half-#{pair.left_id}")
      assert has_element?(live, "#pair-#{pair.id}-half-#{pair.right_id}")
      assert html =~ "One pair to decide."
      refute html =~ ~r/nobody has decided/i
      assert has_element?(live, "#rail-findings", "1 finding")
    end

    test "Decide how opens the levels in the pair's own words, with nothing chosen",
         %{conn: conn, pair: pair} = context do
      {kept, other} = halves(pair, context)
      kept_name = if kept == context.studio, do: "Iron Fist", else: "Iron Fist (live)"
      other_name = if other == context.studio, do: "Iron Fist", else: "Iron Fist (live)"

      {:ok, live, _html} = live(conn, ~p"/findings")
      live |> element("#decide-how-#{pair.id}") |> render_click()

      assert has_element?(live, "#decide-how-#{pair.id}[aria-expanded=true]")
      assert has_element?(live, "label[for=level-#{pair.id}-same_work]", "The same song")

      assert has_element?(
               live,
               "label[for=level-#{pair.id}-same_expression]",
               "The same recording"
             )

      assert has_element?(
               live,
               "#level-#{pair.id}-same_work-said",
               "Both recordings stay, as two recordings of one song. " <>
                 "From #{isolated(other_name)}, its own song goes to the recycle bin."
             )

      assert has_element?(live, "#kept-#{pair.id}-#{kept.holding}[checked]")
      assert has_element?(live, "label[for=kept-#{pair.id}-#{kept.holding}]", kept_name)
      refute has_element?(live, "#deciding-#{pair.id} input[name=level][checked]")
      assert has_element?(live, "#decide-#{pair.id}[disabled]", "Decide")
      assert has_element?(live, "#decide-why-#{pair.id}", "Choose what they are first.")
    end

    test "a level the pair does not admit is offered disabled, with its reason", %{
      conn: conn,
      member: member,
      studio: studio
    } do
      {:ok, %{digital_item: copy}} =
        Pluteus.Actor.as(member.id, fn ->
          Catalog.create_digital_item(studio.manifestation, "Iron Fist, again")
        end)

      {:ok, again} = Dedup.propose(studio.holding, copy.id, member.id)

      {:ok, live, _html} = live(conn, ~p"/findings")
      live |> element("#decide-how-#{again.id}") |> render_click()

      assert has_element?(live, "#level-#{again.id}-same_manifestation[disabled]")

      assert has_element?(
               live,
               "#level-#{again.id}-same_manifestation-said",
               "They are already one track."
             )

      refute has_element?(live, "#level-#{again.id}-same_holding[disabled]")
    end
  end

  describe "§14.1. Whoever decides is named, here and in the chrome" do
    test "a principal with a person of their own is named by that person", %{pair: pair} do
      subject = a_subject()

      Pluteus.Actor.as(Principals.system!().id, fn ->
        {:ok, %{res: person}} = Catalog.create_named_res(:person, "Ada Lovelace")
        {:ok, principal} = Principals.create_principal(%{role: "member", person_id: person.id})
        {:ok, _bound} = Principals.bind_identity(principal.id, issuer(), subject)
      end)

      conn =
        build_conn()
        |> through_proxy(subject)
        |> on_a_surface()
        |> Plug.Conn.put_req_header("accept", "text/html")

      {:ok, live, _html} = live(conn, ~p"/findings")
      live |> element("#decide-how-#{pair.id}") |> render_click()

      assert has_element?(live, "#identity-principal", "Ada Lovelace")

      assert has_element?(
               live,
               "#deciding-#{pair.id}",
               "Recorded against #{isolated("Ada Lovelace")}."
             )
    end
  end

  describe "§8.3. Deciding at the level and with the name a person chooses" do
    test "records both, and the card leaves saying what was decided and where to look",
         %{conn: conn, pair: pair} = context do
      {first, second} = halves(pair, context)

      {:ok, live, _html} = live(conn, ~p"/findings")
      live |> element("#decide-how-#{pair.id}") |> render_click()

      chosen = %{"pair" => pair.id, "level" => "same_work", "kept" => second.holding}
      live |> deciding(pair) |> render_change(chosen)

      assert has_element?(live, "#decide-#{pair.id}", "Decide: the same song")
      refute has_element?(live, "#decide-#{pair.id}[disabled]")

      live |> deciding(pair) |> render_submit(chosen)

      assert %Candidate{decision: :same_work, decided_by: decided_by} =
               Repo.get!(Candidate, pair.id)

      refute is_nil(decided_by)
      assert {:live, _} = Lifecycle.state(second.work)
      assert {:recycled, _, _} = Lifecycle.state(first.work)

      refute has_element?(live, "#pair-#{pair.id}")
      assert has_element?(live, "#findings-decided", "is the same song as")

      assert has_element?(
               live,
               "#findings-decided-open[href='/works/#{second.work}']",
               "Open the song"
             )

      assert has_element?(live, "#rail-findings", "0 findings")
    end

    test "Not the same decides them distinct, and they are asked about no more",
         %{conn: conn, pair: pair} do
      {:ok, live, _html} = live(conn, ~p"/findings")
      live |> element("#not-the-same-#{pair.id}") |> render_click()

      assert Repo.get!(Candidate, pair.id).decision == :distinct
      assert Dedup.undecided() == []
      assert has_element?(live, "#findings-decided", "are not the same")
      refute has_element?(live, "#findings-decided-open")
    end

    test "a level the surface never offered raises rather than being decided",
         %{conn: conn, pair: pair} do
      {:ok, live, _html} = live(conn, ~p"/findings")
      live |> element("#decide-how-#{pair.id}") |> render_click()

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
  end
end
