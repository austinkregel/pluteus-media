defmodule PluteusWeb.FindingDecidingCostTest do
  @moduledoc "Query cost of opening one place held twice, and one pair."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.DataCase, only: [queries_during: 1]
  import Pluteus.HeldTwiceFixtures

  alias Pluteus.Actor
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Sets
  alias Pluteus.Principals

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

  test "spec-10 §16.1 a place costs as much however much it holds, and draws a page of it",
       %{conn: conn, actor: actor} do
    written(actor, fn -> seasons!("Copper Tides", 1..51) end)
    {few, 50} = place_cost(conn)

    written(actor, fn -> seasons!("Copper Tides, again", 1..90) end)
    {many, 50} = place_cost(conn)

    assert many == few, "#{few} queries for 51 files held twice and #{many} for 141"
  end

  test "spec-10 §16.1 a pair costs as much however many others wait", %{conn: conn, actor: actor} do
    written(actor, fn -> pairs!(actor, 1..2) end)
    few = pair_cost(conn)

    written(actor, fn -> pairs!(actor, 3..40) end)
    assert pair_cost(conn) == few
  end

  defp place_cost(conn) do
    %{places: [largest | _others]} = Sets.places(%Profile{})
    test = self()

    queries =
      queries_during(fn ->
        {:ok, _live, html} = live(conn, ~p"/findings/copies/#{largest.key}")
        rows = html |> LazyHTML.from_document() |> LazyHTML.query("#copies-rows tbody tr")
        send(test, {:rows, Enum.count(rows)})
      end)

    assert_received {:rows, rows}
    {length(queries), rows}
  end

  defp pair_cost(conn) do
    [%{id: id} | _others] = Sets.pairs()
    length(queries_during(fn -> {:ok, _live, _html} = live(conn, ~p"/findings/pairs/#{id}") end))
  end

  defp written(actor, write) do
    Actor.as(actor, write)
    :ok = Actor.set("")
  end

  defp seasons!(name, numbers) do
    series = series!(name)

    for season <- 1..2, number <- numbers do
      episode!(series, {season, number}, "#{number}", "shows/#{name}/#{season}/#{number}.mkv",
        bytes: "#{name} #{number}"
      )
    end

    Dedup.detect()
  end

  defp pairs!(actor, numbers) do
    for number <- numbers do
      [one, other] =
        for take <- ["a", "b"] do
          held!("Take #{number}", "music_recording", "music/#{take}/#{number}.flac",
            bytes: "#{take} #{number}",
            media_class: :audio,
            format: "fmt/279"
          )
        end

      {:ok, _pair} = Dedup.propose(one.holding, other.holding, actor)
    end
  end
end
