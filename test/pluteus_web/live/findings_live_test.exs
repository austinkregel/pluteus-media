defmodule PluteusWeb.FindingsLiveTest do
  @moduledoc """
  The findings surface ([spec-10] §16.1), and the vocabulary it carries.

  §16.1 puts a failure where it can be seen rather than in a log, and §5.2 fixes what a
  surface may say about a value that is not there. The vocabulary is on this surface
  because this is where a person comes when something is not as they expected, and the
  difference between *nobody looked* and *a tool tried and could not* is the difference
  between waiting and acting.
  """

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Ingest
  alias Pluteus.Principals
  alias PluteusWeb.Absence

  setup %{conn: conn} do
    _system = Principals.system!()

    # §4.1 forks this address on what was asked for, and `*/*` is not HTML: without the
    # header the request is answered as the representation and there is no session.
    conn =
      conn
      |> through_proxy(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn}
  end

  describe "§16.1. A failure reaches a person" do
    test "a finding is listed, grouped by what went wrong", %{conn: conn} do
      recorded("text_is_not_utf8")

      {:ok, _live, html} = live(conn, ~p"/findings")

      assert html =~ "text_is_not_utf8"
      assert html =~ "One finding."
    end

    test "nothing outstanding says so", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/findings")

      assert html =~ "Nothing is outstanding."
    end
  end

  describe "§5.2. Eight states, and no surface renders two of them alike" do
    test "every state is in the vocabulary, named and defined as §5.2 states it",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      named = Absence.established() ++ Absence.asserted()
      assert [_, _, _, _, _, _, _, _] = named

      for {_state, name, means} <- named do
        assert has_element?(live, "#findings-vocabulary dt", name)
        assert has_element?(live, "#findings-vocabulary dd", means)

        # A definition is what the state means, not its name said again.
        refute String.downcase(means) == String.downcase(name)
      end

      # Every state a surface may report is among them.
      for state <- Absence.states() do
        assert Enum.any?(named, &(elem(&1, 0) == state)), "#{state} is not in the vocabulary"
      end
    end

    test "the states are in §5.2's two groups, the catalogue's and a person's",
         %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(
               live,
               "#findings-vocabulary h3",
               "Established by the catalogue and the derivation record"
             )

      assert has_element?(live, "#findings-vocabulary h3", "Asserted by a person")
      assert has_element?(live, "#findings-vocabulary dt", "Attempted, failed")
      assert has_element?(live, "#findings-vocabulary dt", "Sought, not found")
    end

    test "Held carries no marker, and every other state carries its own", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, "#vocabulary-held", "Held")
      refute has_element?(live, "#vocabulary-held svg")

      for {state, _name, _means} <- tl(Absence.established()) ++ Absence.asserted() do
        assert has_element?(live, "#vocabulary-#{state} svg")
      end
    end

    test "the rail says this is the findings surface", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/findings")

      assert has_element?(live, ~s|#rail-findings[aria-current="page"]|)
      assert has_element?(live, ~s|#top-bar-findings[aria-current="page"]|)
    end
  end

  # A finding names what it is about, which the database holds it to: this one is about
  # bytes at a location, which is the subject a stray-byte finding carries.
  defp recorded(kind) do
    Ingest.record_finding(%{
      stage: :normalize,
      kind: kind,
      permanent: false,
      detail: %{},
      location: "a6/89/#{Ecto.UUID.generate()}",
      recorded_at: DateTime.utc_now()
    })
  end
end
