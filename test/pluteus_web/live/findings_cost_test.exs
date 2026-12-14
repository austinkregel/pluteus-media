defmodule PluteusWeb.FindingsCostTest do
  @moduledoc """
  What opening the findings surface costs ([spec-10] §16.1).

  A pass over a library raises pairs by the hundred, and the surface says where each half
  is held, what it is called, who proposed the pair and what each agent is credited on. The
  number of queries that takes is asserted directly.

  Not async: the repo's telemetry is process-wide, so a test running beside this would put
  its own queries in the stream being counted.
  """

  use PluteusWeb.ConnCase, async: false

  import Pluteus.DataCase, only: [queries_during: 1]

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Dedup
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals

  # The pairs `outstanding/1` raises each time.
  @raised 6

  setup %{conn: conn, actor: actor} do
    _system = Principals.system!()

    conn =
      conn
      |> through_proxy(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    # An identity is admitted as a member by its first request, which no later one repeats.
    {:ok, _live, _html} = live(conn, ~p"/findings")

    %{conn: conn, actor: actor.id}
  end

  test "the cost does not grow with how much is outstanding", %{conn: conn, actor: actor} do
    written(actor, fn -> outstanding(1) end)
    one = cost(conn, @raised)

    written(actor, fn -> for number <- 2..11, do: outstanding(number) end)
    many = cost(conn, 11 * @raised)

    assert many == one,
           "the findings surface cost #{one} queries for #{@raised} pairs and #{many} for " <>
             "#{11 * @raised}"
  end

  test "each kind of pair is said in its own words", %{conn: conn, actor: actor} do
    written(actor, fn -> outstanding(1) end)
    {:ok, live, _html} = live(conn, ~p"/findings")

    for said <- [
          "Proposed by #{isolated("Member 1")}",
          "#{isolated("Take 1")} and #{isolated("Take 1, live")} may be the same.",
          "#{isolated("A recording, with Performer 1.")} and " <>
            "#{isolated("A recording, with Performer 1.")} may be the same.",
          "#{isolated("First release 1")}, track 1 and " <>
            "#{isolated("Second release 1")}, track 1 may be the same.",
          "#{isolated("Sung 1")} and #{isolated("Sung 1, live")} were decided to be one song.",
          "#{isolated("Heard 1")} and #{isolated("Heard 1, again")} were decided to be one " <>
            "recording.",
          "#{isolated("Band 1")}, credited on 1 release",
          "#{isolated("The Band 1")}, credited on 1 release"
        ] do
      assert has_element?(live, "#findings-pairs", said), "the surface does not say #{said}"
    end
  end

  defp cost(conn, pairs) do
    queries =
      queries_during(fn ->
        {:ok, live, _html} = live(conn, ~p"/findings")

        shown =
          live |> render() |> LazyHTML.from_document() |> LazyHTML.query("article[id^=pair-]")

        assert Enum.count(shown) == pairs
      end)

    length(queries)
  end

  # Written as the sandbox's member, with no actor left set for the page to inherit.
  defp written(actor, write) do
    Actor.as(actor, write)
    :ok = Actor.set("")
  end

  defp outstanding(number) do
    {:ok, %{res: person}} = Catalog.create_named_res(:person, "Member #{number}")
    {:ok, member} = Principals.create_principal(%{role: "member", person_id: person.id})

    open!(song!("Take #{number}"), song!("Take #{number}, live"), member)
    open!(unnamed!(number, person), unnamed!(number, person), member)

    open!(
      on_release!(song!("Opening #{number}"), "First release #{number}"),
      on_release!(song!("Opening #{number}, remastered"), "Second release #{number}"),
      member
    )

    equated!(song!("Sung #{number}"), song!("Sung #{number}, live"), :same_work, member)
    equated!(song!("Heard #{number}"), song!("Heard #{number}, again"), :same_expression, member)

    {:ok, _pair} =
      Dedup.propose(
        credited!("Band #{number}", Ecto.UUID.generate()),
        credited!("The Band #{number}", nil),
        member.id
      )
  end

  defp open!(one, other, member) do
    {:ok, pair} = Dedup.propose(one.holding, other.holding, member.id)
    pair
  end

  # A pair decided at a level, with the report of it that waits to be seen.
  defp equated!(one, other, level, member) do
    pair = open!(one, other, member)
    {:ok, _decided} = Dedup.decide(pair.id, level, member.id, kept: one.holding)

    Ingest.record_finding(%{
      stage: :match,
      kind: "equated",
      permanent: true,
      digital_item_id: one.holding,
      detail: %{"candidate" => pair.id}
    })
  end

  defp song!(name) do
    {:ok, %{work: work, manifestation: manifestation}} = Catalog.create_work(name)
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "music_recording", :automatic)
    {:ok, %{digital_item: holding}} = Catalog.create_digital_item(manifestation.id, name)

    %{work: work.id, manifestation: manifestation.id, holding: holding.id}
  end

  # A recording carrying only one person's own name for it, which nobody else is shown.
  defp unnamed!(number, person) do
    song =
      song!(%{nomen_string: "Mine #{number}", assigner_id: person.id, assigner_kind: person.kind})

    :ok = Credits.record({:work, song.work}, :artist, [{"Performer #{number}", nil}])
    song
  end

  defp on_release!(song, name) do
    {:ok, %{work: work, expression: expression, manifestation: release}} =
      Catalog.create_work(name)

    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "album", :automatic)
    {:ok, %{manifestation: medium}} = Catalog.add_manifestation(expression.id, name)
    {:ok, _} = Catalog.add_manifestation_part(release.id, medium.id, 1)
    {:ok, _} = Catalog.add_manifestation_part(medium.id, song.manifestation, 1)

    song
  end

  defp credited!(name, musicbrainz_id) do
    {:ok, %{work: work}} = Catalog.create_work("By #{name}")
    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), "album", :automatic)
    :ok = Credits.record({:work, work.id}, :artist, [{name, musicbrainz_id}])

    Credits.artist_for(name, musicbrainz_id).id
  end
end
