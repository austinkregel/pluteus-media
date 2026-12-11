defmodule PluteusWeb.SameAgentTest do
  @moduledoc """
  Saying two records are one agent, from where a person notices it (spec-03 §8.3's *same
  agent*, [spec-10] §15.4): the agent's page raises the pair, the findings surface decides
  it, and the page of the agent kept says it was decided and changes it.
  """

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle
  alias Pluteus.Principals
  alias Pluteus.Repo

  @identified "ae1b47d5-5128-431c-9d30-e08fd90e0767"

  setup %{conn: conn} do
    identified =
      credited("In Keeping Secrets of Silent Earth: 3", "Coheed and Cambria", @identified)

    named = credited("Good Apollo", "Coheed & Cambria", nil)
    {:ok, member} = Principals.create_principal(%{role: "member"})

    # The sandbox attributes the setup's writes to a member, on the connection the page
    # shares. A deployed page has no such actor, so it is cleared: every write the page
    # makes is then refused unless the page itself attributes it.
    :ok = Pluteus.Actor.set("")

    %{
      conn:
        conn
        |> through_proxy(a_subject())
        |> on_a_surface()
        |> Plug.Conn.put_req_header("accept", "text/html"),
      identified: identified,
      named: named,
      member: member.id
    }
  end

  describe "spec-03 §8.3. An agent's page raises the pair" do
    test "the finder offers the other record, said by what it is credited on and who named it",
         %{conn: conn, identified: identified, named: named} do
      {:ok, live, _html} = live(conn, "/artists/#{identified}")

      live |> element("#agent-same") |> render_click()

      assert has_element?(live, "#agent-same[aria-expanded=true]")

      assert has_element?(
               live,
               "label[for=same-agent-find]",
               "Which artist is the same as Coheed and Cambria?"
             )

      live |> form("#same-agent-form", %{"typed" => "Coheed"}) |> render_change()

      assert has_element?(live, "#same-agent-offer-#{named}", "Coheed & Cambria")

      assert has_element?(
               live,
               "#same-agent-offer-#{named}-said",
               "Credited on 1 release · named by the files' tags"
             )

      refute has_element?(live, "#same-agent-offer-#{identified}")

      # Said beside the field, and announced, so a person typing is told what was found.
      assert has_element?(live, "#same-agent-found", "One artist known by that.")
      assert has_element?(live, "#shell-announcement", "One artist known by that.")
      assert has_element?(live, "#same-agent-find[data-found=Coheed]")
    end

    test "names beginning with what was typed come first, the count is of all, and a label is not offered",
         %{conn: conn, identified: identified, named: named, member: member} do
      as(member, fn ->
        for n <- 1..9, do: credited("Release #{n}", "Taco Band #{n}", nil)

        {:ok, %{res: label}} =
          Catalog.create_named_res(:collective_agent, %{
            nomen_string: "Coast Records",
            provenance: :automatic
          })

        Repo.insert!(%Pluteus.Ingest.IssuerKey{key: "Coast Records", issuer_id: label.id})
      end)

      {:ok, live, _html} = live(conn, "/artists/#{identified}")
      live |> element("#agent-same") |> render_click()
      live |> form("#same-agent-form", %{"typed" => "Co"}) |> render_change()

      offered =
        live
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query(~s|[id^="same-agent-offer-"]:not([id$="-said"])|)
        |> Enum.map(&(&1 |> LazyHTML.attribute("id") |> List.first()))

      first = "same-agent-offer-#{named}"
      assert [^first, _2, _3, _4, _5, _6, _7, _8] = offered
      refute render(live) =~ "Coast Records"

      assert has_element?(
               live,
               "#same-agent-found",
               "The first eight of ten artists known by that. Type more to narrow them."
             )
    end

    test "a pair already decided not to be the same is offered disabled, saying so",
         %{conn: conn, identified: identified, named: named, member: member} do
      as(member, fn ->
        {:ok, pair} = Dedup.propose(identified, named, member)
        {:ok, _} = Dedup.decide(pair.id, :distinct, member)
      end)

      {:ok, live, _html} = live(conn, "/artists/#{identified}")
      live |> element("#agent-same") |> render_click()
      live |> form("#same-agent-form", %{"typed" => "Coheed"}) |> render_change()

      assert has_element?(live, "#same-agent-offer-#{named}[disabled]")

      assert has_element?(
               live,
               "#same-agent-offer-#{named}-said",
               "These two were decided not to be the same"
             )
    end

    test "a record a source names as another agent is offered disabled, saying so",
         %{conn: conn, identified: identified, member: member} do
      other =
        as(member, fn ->
          credited("Jane Doe", "Converge", "2e0ef12a-3b6f-4d1b-9e64-2a5c8d0a1f00")
        end)

      {:ok, live, _html} = live(conn, "/artists/#{identified}")
      live |> element("#agent-same") |> render_click()
      live |> form("#same-agent-form", %{"typed" => "o"}) |> render_change()

      assert has_element?(live, "#same-agent-offer-#{other}[disabled]")

      assert has_element?(
               live,
               "#same-agent-offer-#{other}-said",
               "Both carry a MusicBrainz identifier, and MusicBrainz names them as two"
             )
    end

    test "choosing one raises the pair and opens it on the findings surface",
         %{conn: conn, identified: identified, named: named} do
      {:ok, live, _html} = live(conn, "/artists/#{identified}")
      live |> element("#agent-same") |> render_click()
      live |> form("#same-agent-form", %{"typed" => "Coheed"}) |> render_change()

      assert {:error, {:live_redirect, %{to: to}}} =
               live |> element("#same-agent-offer-#{named}") |> render_click()

      [left, right] = Enum.sort([identified, named])
      pair = Repo.get_by!(Candidate, left_id: left, right_id: right)

      assert pair.signal == :member
      assert to == "/findings?pair=#{pair.id}"
    end
  end

  describe "spec-03 §8.3. The findings surface decides it" do
    setup %{identified: identified, named: named, member: member} do
      {:ok, pair} = as(member, fn -> Dedup.propose(identified, named, member) end)
      %{pair: pair}
    end

    test "the card says what the two are and what deciding them moves",
         %{conn: conn, pair: pair, named: named} do
      {:ok, live, _html} = live(conn, ~p"/findings?#{[pair: pair.id]}")

      assert has_element?(live, "#pair-#{pair.id}", "Two artists may be one.")
      refute has_element?(live, "#pair-#{pair.id}", "Nobody has decided")

      assert has_element?(
               live,
               "#pair-#{pair.id}-half-#{named}",
               "#{isolated("Coheed & Cambria")}, credited on 1 release"
             )

      assert has_element?(live, "#what-#{pair.id}", "The same artist")

      assert has_element?(
               live,
               "#moves-#{pair.id}",
               "Every credit naming #{isolated("Coheed & Cambria")} moves to the one artist: " <>
                 "1 in all."
             )

      assert has_element?(
               live,
               "#moves-#{pair.id}",
               "The name #{isolated("Coheed & Cambria")} stays"
             )

      assert has_element?(
               live,
               "#moves-#{pair.id}",
               "#{isolated("Coheed & Cambria")} goes to the recycle bin."
             )

      assert has_element?(
               live,
               "label[for=kept-#{pair.id}-#{named}]",
               "As the files' tags name it"
             )

      assert has_element?(live, "#decide-#{pair.id}", "Decide: the same artist")
    end

    test "deciding it keeps the chosen record and recycles the other",
         %{conn: conn, pair: pair, identified: identified, named: named} do
      {:ok, live, _html} = live(conn, ~p"/findings?#{[pair: pair.id]}")

      live
      |> form("#deciding-#{pair.id}", %{
        "pair" => pair.id,
        "level" => "same_agent",
        "kept" => identified
      })
      |> render_submit()

      assert has_element?(
               live,
               "#findings-decided",
               "You decided #{isolated("Coheed & Cambria")} is the same artist as " <>
                 "#{isolated("Coheed and Cambria")}."
             )

      assert Repo.get!(Candidate, pair.id).decision == :same_agent
      assert {:recycled, _res, _recycling} = Lifecycle.state(named)
    end

    test "keeping a record known only as an artist over a group is refused, saying which to keep",
         %{conn: conn, pair: pair, identified: identified, named: named, member: member} do
      {:ok, _} = as(member, fn -> Catalog.narrow(identified, :collective_agent) end)
      {:ok, live, _html} = live(conn, ~p"/findings?#{[pair: pair.id]}")

      # It opens on the name whose record may be kept.
      assert has_element?(live, "#kept-#{pair.id}-#{identified}[checked]")

      live
      |> form("#deciding-#{pair.id}", %{
        "pair" => pair.id,
        "level" => "same_agent",
        "kept" => named
      })
      |> render_change()

      assert has_element?(live, "#decide-#{pair.id}[disabled]")

      assert has_element?(
               live,
               "#refused-#{pair.id}",
               "keep #{isolated("Coheed and Cambria")}'s record and the name it has"
             )
    end
  end

  describe "spec-01 §7.4. An identifier is not a name an agent is known by" do
    test "an identified artist is headed by its name and lists no identifier beside it",
         %{conn: conn, identified: identified} do
      {:ok, live, _html} = live(conn, "/artists/#{identified}")

      assert has_element?(live, "#agent-name", "Coheed and Cambria")
      refute has_element?(live, "#agent-also")
    end
  end

  describe "[spec-10] §15.3. A name the household gave is said to be the household's" do
    test "even on a record a source identifies", %{
      conn: conn,
      identified: identified,
      named: named,
      member: member
    } do
      pair =
        as(member, fn ->
          {:ok, _} = Catalog.name_for_household(identified, "Coheed and Cambria (band)", member)
          {:ok, pair} = Dedup.propose(identified, named, member)
          pair
        end)

      {:ok, live, _html} = live(conn, ~p"/findings?#{[pair: pair.id]}")

      assert has_element?(
               live,
               "label[for=kept-#{pair.id}-#{identified}]",
               "As the household names it"
             )

      assert has_element?(
               live,
               "label[for=kept-#{pair.id}-#{named}]",
               "As the files' tags name it"
             )
    end
  end

  describe "[spec-10] §15.4. The page of the agent kept says it, and changes it" do
    setup %{identified: identified, named: named, member: member} do
      pair =
        as(member, fn ->
          {:ok, pair} = Dedup.propose(identified, named, member)
          {:ok, _decided} = Dedup.decide(pair.id, :same_agent, member, kept: identified)
          pair
        end)

      %{pair: pair}
    end

    test "Not right? undoes it, and the other record is back",
         %{conn: conn, pair: pair, identified: identified, named: named} do
      {:ok, live, _html} = live(conn, "/artists/#{identified}")

      assert has_element?(
               live,
               "#agent-decided-#{pair.id}",
               "One artist with #{isolated("Coheed & Cambria")}, decided by"
             )

      live |> element("#decide-how-#{pair.id}") |> render_click()

      live
      |> form("#deciding-#{pair.id}", %{"pair" => pair.id, "level" => "distinct"})
      |> render_submit()

      assert Repo.get!(Candidate, pair.id).decision == :distinct
      assert {:live, _res} = Lifecycle.state(named)
      refute has_element?(live, "#agent-decided-#{pair.id}")
    end
  end

  describe "spec-05 §10. Two records of an identical name" do
    test "are one artist, asked of nobody, and the artist says so with Not right?", %{
      conn: conn,
      identified: identified,
      member: member
    } do
      same =
        as(member, fn ->
          same = credited("Delirium Trigger", "Coheed and Cambria", nil)
          Dedup.detect()
          same
        end)

      [left, right] = Enum.sort([identified, same])
      pair = Repo.get_by!(Candidate, left_id: left, right_id: right)

      {:ok, findings, _html} = live(conn, ~p"/findings")
      refute has_element?(findings, "#pair-#{pair.id}")

      {:ok, artist, _html} = live(conn, ~p"/artists/#{identified}")

      assert has_element?(
               artist,
               "#agent-decided-#{pair.id}",
               "One artist with #{isolated("Coheed and Cambria")}, since the two carry the same name, joined on"
             )

      assert has_element?(artist, "#decide-how-#{pair.id}", "Not right?")
    end
  end

  # A fixture written after the page's actor is cleared, attributed to the member writing it.
  defp as(member, write), do: Pluteus.Actor.as(member, write)

  # A work crediting a name, by an identifier where it carries one, placed as placement
  # places it; answered as the artist it credits.
  defp credited(title, name, musicbrainz_id) do
    {:ok, %{work: work}} = Catalog.create_work(%{nomen_string: title, provenance: :automatic})
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "album", :automatic)
    :ok = Credits.record({:work, work.id}, :artist, [{name, musicbrainz_id}])

    Credits.artist_for(name, musicbrainz_id).id
  end
end
