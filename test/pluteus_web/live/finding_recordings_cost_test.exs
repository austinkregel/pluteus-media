defmodule PluteusWeb.FindingRecordingsCostTest do
  @moduledoc "Query cost of opening the damaged recordings."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.DataCase, only: [queries_during: 1]
  import Pluteus.HeldTwiceFixtures, only: [album!: 1]
  import Pluteus.RecordingFixtures

  alias Pluteus.Actor
  alias Pluteus.Principals

  setup %{conn: conn, actor: actor} do
    _system = Principals.system!()

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    {:ok, _live, _html} = live(conn, ~p"/findings/recordings")

    %{conn: conn, actor: actor.id}
  end

  test "spec-10 §16.1 the cost does not grow with how much is damaged, nor the rows drawn past a page",
       %{conn: conn, actor: actor} do
    damaged(actor, 1..2)
    {few, 6} = cost(conn)

    damaged(actor, 3..30)
    {many, rows} = cost(conn)

    assert many == few, "#{few} queries for 6 damaged recordings and #{many} for 90"
    assert rows == 60
  end

  defp cost(conn) do
    test = self()

    queries =
      queries_during(fn ->
        {:ok, live, _html} = live(conn, ~p"/findings/recordings")

        rows =
          live
          |> render()
          |> LazyHTML.from_document()
          |> LazyHTML.query("#recordings section li")
          |> Enum.count()

        send(test, {:rows, rows})
      end)

    assert_received {:rows, rows}
    {length(queries), rows}
  end

  defp damaged(actor, numbers) do
    Actor.as(actor, fn ->
      for number <- numbers do
        album = album!("Album #{number}")
        folder = "music/Artist #{number}"

        %{held: held} = cut_short!(album, 1, "T", "#{folder}/a/1.flac", {number, 9_000})
        credited!(held.work, :artist, "Artist #{number}")
        partly_unwritten!(album, 2, "T", "#{folder}/b/1.mp3", number)
        misplaced!(album, 3, "T", "#{folder}/c/1.mp3", 9_000)
      end
    end)

    :ok = Actor.set("")
  end
end
