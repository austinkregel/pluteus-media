defmodule PluteusWeb.OutstandingTest do
  @moduledoc "What the rail and the top bar say waits for a person, on every page, and what it costs."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.DataCase, only: [queries_during: 1]
  import Pluteus.FindingFixtures
  import Pluteus.HeldTwiceFixtures, only: [held!: 4]

  alias Pluteus.Assets
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Sets
  alias Pluteus.Principals
  alias PluteusWeb.Chrome

  setup %{conn: conn} do
    _system = Principals.system!()

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn}
  end

  test "spec-10 §16.1 a finding nobody need decide is not said to wait for a decision",
       %{conn: conn} do
    found!("position_taken", lying!("music", "An Artist/01.flac"))

    assert Chrome.outstanding() == %{damaged: 0, to_decide: 0}
    assert said(conn) == "Nothing to decide"
  end

  test "spec-10 §16.1 files held more than once count once each, however many copies there are",
       %{conn: conn} do
    for number <- 1..4, do: copy!("Lantern Bay", "take #{number}")
    for number <- 1..2, do: copy!("The Wren", "take #{number}")
    Dedup.detect()
    proposed!("Harbour")

    assert %{sets: 2, pairs: 1} = Sets.counts()
    assert Chrome.outstanding() == %{damaged: 0, to_decide: 3}
    assert said(conn) == "3 to decide"
  end

  test "spec-10 §16.1 a damaged file is said before what waits for a decision", %{conn: conn} do
    proposed!("Harbour")
    [changed, mended] = for name <- ["Changed", "Mended"], do: copy!(name, name).asset

    for {asset, outcome, day} <- [
          {changed, :verified, 1},
          {changed, :mismatched, 2},
          {mended, :unreadable, 1},
          {mended, :verified, 2}
        ] do
      at = DateTime.new!(Date.new!(2026, 12, day), ~T[04:00:00.000000])
      {:ok, _} = Assets.record_verification(asset, outcome, at)
    end

    assert Assets.damaged_count() == length(Assets.findings())
    assert Chrome.outstanding() == %{damaged: 1, to_decide: 1}
    assert said(conn) == "1 damaged"
  end

  test "spec-10 §17.9 damage and what waits for a decision differ in shape, not in colour alone",
       %{conn: conn} do
    marks = ["#rail-findings-count", "#rail-findings-mark", "#top-bar-findings-mark"]

    proposed!("Harbour")
    {:ok, live, _html} = live(conn, ~p"/everything")
    for mark <- marks, do: refute(has_element?(live, "#{mark} svg"), mark)
    for mark <- tl(marks), do: assert(has_element?(live, "#{mark} span"), mark)

    {:ok, _} = Assets.record_verification(copy!("Changed", "one").asset, :mismatched)
    {:ok, live, _html} = live(conn, ~p"/everything")
    for mark <- marks, do: assert(has_element?(live, "#{mark} svg"), mark)
  end

  test "its cost does not grow with what waits" do
    waiting!(1..1)
    few = queries_during(&Chrome.outstanding/0)

    waiting!(2..15)
    many = queries_during(&Chrome.outstanding/0)

    assert %{damaged: 15, to_decide: 30} = Chrome.outstanding()
    assert length(many) == length(few)
    assert Enum.drop(many, 6) == []
  end

  defp waiting!(numbers) do
    for number <- numbers do
      [one, _other] = for copy <- 1..2, do: copy!("Film #{number}", "take #{copy}")
      {:ok, _} = Assets.record_verification(one.asset, :mismatched)
      proposed!("Song #{number}")
    end

    Dedup.detect()
  end

  defp copy!(title, file), do: held!(title, "film", "films/#{title}/#{file}.mkv", bytes: title)

  defp proposed!(name) do
    {:ok, member} = Principals.create_principal(%{role: "member"})

    [one, other] =
      for take <- 1..2,
          do:
            held!("#{name} #{take}", "film", "films/#{name}/#{take}.mkv", bytes: "#{name}#{take}")

    {:ok, pair} = Dedup.propose(one.holding, other.holding, member.id)
    pair
  end

  defp said(conn) do
    {:ok, live, _html} = live(conn, ~p"/everything")
    html = live |> render() |> LazyHTML.from_document()
    said = html |> LazyHTML.query("#rail-findings-count") |> LazyHTML.text() |> String.trim()

    assert html |> LazyHTML.query("#top-bar-findings") |> LazyHTML.attribute("aria-label") ==
             ["Findings · #{said}"]

    said
  end
end
