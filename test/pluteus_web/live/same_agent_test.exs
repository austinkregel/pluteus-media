defmodule PluteusWeb.SameAgentTest do
  @moduledoc "Saying two records are one agent, from the agent's page."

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

    :ok = Pluteus.Actor.set("")

    %{
      conn:
        conn
        |> signed_in_as(a_subject())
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

      assert has_element?(live, "label[for=same-agent-find]", "Same artist as Coheed and Cambria")

      live |> form("#same-agent-form", %{"typed" => "Coheed"}) |> render_change()

      assert has_element?(live, "#same-agent-offer-#{named}", "Coheed & Cambria")

      assert has_element?(
               live,
               "#same-agent-offer-#{named}-said",
               "Credited on 1 release · named by the files' tags"
             )

      refute has_element?(live, "#same-agent-offer-#{identified}")

      assert has_element?(live, "#same-agent-found", "1 artist")
      assert has_element?(live, "#shell-announcement", "1 artist")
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

      assert has_element?(live, "#same-agent-found", "8 of 10 artists")
      refute has_element?(live, "#same-agent-found", "Type more")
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

      assert has_element?(live, "#same-agent-offer-#{named}-said", "Already decided not the same")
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
               "MusicBrainz names them as two"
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
      assert to == "/findings/pairs/#{pair.id}"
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
               "Joined with #{isolated("Coheed & Cambria")} ·"
             )

      assert has_element?(live, "#agent-decided-#{pair.id}", "· No person")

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
      assert has_element?(findings, "#findings-to-decide", "Nothing to decide")

      {:ok, artist, _html} = live(conn, ~p"/artists/#{identified}")

      assert has_element?(
               artist,
               "#agent-decided-#{pair.id}",
               "Joined with #{isolated("Coheed and Cambria")} ·"
             )

      assert has_element?(artist, "#agent-decided-#{pair.id}", "· same name")

      assert has_element?(
               artist,
               ~s|#decide-how-#{pair.id}[aria-describedby="agent-decided-said-#{pair.id}"]|,
               "Change"
             )
    end
  end

  defp as(member, write), do: Pluteus.Actor.as(member, write)

  defp credited(title, name, musicbrainz_id) do
    {:ok, %{work: work}} = Catalog.create_work(%{nomen_string: title, provenance: :automatic})
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "album", :automatic)
    :ok = Credits.record({:work, work.id}, :artist, [{name, musicbrainz_id}])

    Credits.artist_for(name, musicbrainz_id).id
  end
end
