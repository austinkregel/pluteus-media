defmodule PluteusWeb.FindingsNumberingTest do
  @moduledoc "Episodes numbered only by their file names, offered on the page of their kind."

  use PluteusWeb.ConnCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Principals
  alias Pluteus.Repo

  @t0 ~U[2026-12-15 12:00:00.000000Z]

  @kind "/findings/kinds/numbered_only_by_file_name"

  setup %{conn: conn} do
    _system = Principals.system!()
    inbox = inbox!()
    prefix = unique_prefix()

    files =
      for {name, duration} <- [
            {"Pinwheel - S03E07 - Square Peg.mkv", 1},
            {"Pinwheel - S03E07 - Square Peg (copy).mkv", 2},
            {"Pinwheel - S03E08 - Round Hole.mkv", 3}
          ] do
        path = "#{prefix}/TV/Pinwheel/Season 3/#{name}"
        drop!(inbox, path, media!(:film, duration: duration))
        path
      end

    acquire_settled!(inbox, @t0)
    place_all!(inbox)

    [first, copy, next] = for file <- files, do: hd(Ingest.acquisitions_from(file))

    :ok = Pluteus.Actor.set("")

    conn =
      conn
      |> signed_in_as(a_subject())
      |> on_a_surface()
      |> Plug.Conn.put_req_header("accept", "text/html")

    %{conn: conn, first: first, copy: copy, next: next}
  end

  defp offer(acquisition) do
    [finding] =
      for %Finding{kind: "numbered_only_by_file_name"} = finding <- Ingest.open_findings(),
          finding.acquisition_id == acquisition.id,
          do: finding

    finding
  end

  defp position(acquisition) do
    manifestation = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id
    [%{position: position}] = Catalog.wholes_of(manifestation)
    position
  end

  defp number!(conn, acquisition) do
    {:ok, live, _html} = live(conn, "#{@kind}?finding=#{offer(acquisition).id}")
    live |> element("#finding-number", "Number it") |> render_click()
    render_async(live)
    live
  end

  test "spec-04 §6.3 spec-10 §16.1 the page says what each file name gives, and offers to number them",
       %{conn: conn, first: first, next: next} do
    {:ok, live, _html} = live(conn, @kind)

    assert has_element?(live, "#findings-kind-title", "Unplaced episode")
    assert has_element?(live, "#kind-group", "Pinwheel")
    assert has_element?(live, "#kind-number", "Number 3 episodes")
    assert has_element?(live, "#finding-#{offer(first).id}", "Season 3, episode 7")
    assert has_element?(live, "#finding-#{offer(next).id}", "Season 3, episode 8")
  end

  test "spec-04 §6.3 spec-10 §16.1 Number it puts the episode at its place and clears the offer as the person's",
       %{conn: conn, first: first} do
    finding = offer(first)
    live = number!(conn, first)

    assert position(first) == 3007

    assert %{cleared_by: cleared_by} = Repo.get!(Finding, finding.id)
    refute cleared_by in [nil, Principals.system!().id]

    assert has_element?(live, "#findings-decided", "· season 3, episode 7")
    assert has_element?(live, "#findings-decided-open[href^='/works/']", "Open the episode")
    assert has_element?(live, "#finding-state", "Cleared")
    refute has_element?(live, "#finding-number")
  end

  test "spec-04 §6.3 spec-10 §16.1 Number it on a place another episode holds says so where it can be seen",
       %{conn: conn, first: first, copy: copy} do
    number!(conn, first)
    live = number!(conn, copy)

    assert position(copy) == nil
    assert offer(copy).cleared_at == nil

    assert has_element?(
             live,
             "#flash-error",
             "not numbered · another episode holds season 3, episode 7"
           )
  end

  test "spec-04 §6.3 spec-10 §16.1 numbering them all numbers each it can and says which it left",
       %{conn: conn, first: first, copy: copy, next: next} do
    {:ok, live, _html} = live(conn, @kind)

    live |> element("#kind-number") |> render_click()
    render_async(live)

    assert position(next) == 3008
    assert Enum.sort([position(first), position(copy)]) == [3007, nil]

    assert has_element?(
             live,
             "#findings-decided",
             "2 episodes numbered · 1 not numbered · place taken by another episode"
           )

    assert has_element?(live, "#kind-number", "Number 1 episode")
    assert has_element?(live, "#kind-files", "Season 3, episode 7")
  end

  test "spec-04 §6.3 spec-10 §16.1 one unticked is not numbered", %{
    conn: conn,
    first: first,
    copy: copy,
    next: next
  } do
    {:ok, live, _html} = live(conn, @kind)
    chosen = for file <- [first, next], do: offer(file).id

    live |> form("#kind-choose", %{"chosen" => chosen}) |> render_change()
    live |> element("#kind-number", "Number 2 episodes") |> render_click()
    render_async(live)

    assert {position(first), position(copy), position(next)} == {3007, nil, 3008}
  end

  test "spec-04 §6.3 spec-10 §16.1 setting one aside leaves the episode without a place",
       %{conn: conn, first: first} do
    finding = offer(first)

    {:ok, live, _html} = live(conn, "#{@kind}?finding=#{finding.id}")
    live |> element("#finding-set_aside") |> render_click()

    assert position(first) == nil
    assert %{set_aside_by: by, cleared_at: nil} = Repo.get!(Finding, finding.id)
    refute by in [nil, Principals.system!().id]
  end
end
