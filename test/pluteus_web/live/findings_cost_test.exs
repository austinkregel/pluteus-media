defmodule PluteusWeb.FindingsCostTest do
  @moduledoc "Query cost of opening the findings surface and the page of one kind."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.DataCase, only: [queries_during: 1]
  import Pluteus.FindingFixtures, only: [found!: 2, lying!: 2, picture!: 2]

  alias Pluteus.Actor
  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Findings
  alias Pluteus.HeldTwiceFixtures
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Credits
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals

  @undecided 4

  setup %{conn: conn, actor: actor} do
    _system = Principals.system!()

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    {:ok, _live, _html} = live(conn, ~p"/findings")

    %{conn: conn, actor: actor.id}
  end

  test "spec-10 §16.1 the cost does not grow with how much is outstanding", %{
    conn: conn,
    actor: actor
  } do
    for number <- 1..2, do: written(actor, fn -> everything!(number, actor) end)
    few = costs(conn, 2)

    for number <- 3..11, do: written(actor, fn -> everything!(number, actor) end)
    many = costs(conn, 11)

    assert many == few
  end

  test "each kind of pair is said in its own words", %{conn: conn, actor: actor} do
    written(actor, fn -> outstanding(1) end)

    said_of_each =
      for pair <- Pluteus.Repo.all(Dedup.Candidate), into: "" do
        {:ok, live, _html} = live(conn, ~p"/findings/pairs/#{pair.id}")
        render(live)
      end

    for said <- [
          "Proposed by #{isolated("Member 1")}",
          "May be the same",
          "Take 1, live",
          "Recording · Performer 1",
          "Second release 1",
          "One song now",
          "Sung 1, live",
          "One recording now",
          "Heard 1, again",
          "#{isolated("Band 1")}, credited on 1 release",
          "#{isolated("The Band 1")}, credited on 1 release"
        ] do
      assert said_of_each =~ said, "no pair's page says #{said}"
    end
  end

  defp costs(conn, number) do
    [%{key: pictures} | _rest] = Findings.groups("category_undecided", %Profile{})
    [%{key: joined} | _rest] = Findings.groups("equated", %Profile{})

    for {at, shown, said} <- [
          {~p"/findings", "#findings-pairs", "#{@undecided * number} pairs"},
          {~p"/findings?#{[find: "folder"]}", "#findings-results", "#{2 * number} findings"},
          {~p"/findings/set-aside", "#findings-tab-set-aside", "#{number}"},
          {~p"/findings/cleared", "#findings-cleared-list", nil},
          {~p"/findings/kinds/position_taken", "#findings-kind-open", "#{number} open"},
          {~p"/findings/kinds/category_undecided?#{[group: pictures]}", "#kind-group",
           "#{number}"},
          {~p"/findings/kinds/equated?#{[group: joined]}", "#kind-seen", "Seen #{2 * number}"}
        ],
        into: %{},
        do: {at, length(queries_during(fn -> shows!(conn, at, shown, said) end))}
  end

  defp shows!(conn, at, shown, said) do
    {:ok, live, _html} = live(conn, at)
    if said, do: assert(has_element?(live, shown, said), "#{at} does not say #{said}")
  end

  defp everything!(number, actor) do
    outstanding(number)
    picture!("books", "Folder #{number}/A scan.jpg")
    found!("position_taken", lying!("music", "Folder #{number}/01.flac"))

    aside = found!("position_taken", lying!("music", "Apart #{number}/01.flac"))
    1 = Findings.set_aside({:findings, [aside.id]}, actor)

    cleared = found!("position_taken", lying!("music", "Gone #{number}/01.flac"))
    1 = Findings.try_again({:findings, [cleared.id]}, actor)

    for copy <- 1..2 do
      held =
        HeldTwiceFixtures.held!("Film #{number}", "film", "films/#{number}/#{copy}.mkv",
          bytes: "film #{number}"
        )

      if copy == 1, do: {:ok, _} = Assets.record_verification(held.asset, :mismatched)
    end

    Dedup.detect()
  end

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
