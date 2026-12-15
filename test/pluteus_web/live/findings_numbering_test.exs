defmodule PluteusWeb.FindingsNumberingTest do
  @moduledoc """
  An episode numbered only by its file name is offered on the findings surface, and a person
  numbers it from there or clears it ([spec-04] §6.3, [spec-10] §16.1).

  Three episodes of one show are placed by the real pipeline. Two carry the same season and
  episode in their names, so only one of them can be put there.
  """

  use PluteusWeb.ConnCase, async: true

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Principals
  alias Pluteus.Repo

  @t0 ~U[2026-12-15 12:00:00.000000Z]

  @card "#group-place-numbered_only_by_file_name"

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

    # Placement attributed its own writes. A deployed page has no actor until it sets one,
    # so the sandbox's member is cleared before the page is opened.
    :ok = Pluteus.Actor.set("")

    conn =
      conn
      |> through_proxy(a_subject())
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

  test "the card says what the file name gives, and offers to number them", %{
    conn: conn,
    first: first
  } do
    {:ok, live, _html} = live(conn, ~p"/findings")

    assert has_element?(live, "#{@card} h3", "given only by its file name")

    assert has_element?(
             live,
             "#number-group-place-numbered_only_by_file_name",
             "Number all three"
           )

    assert has_element?(live, "#number-#{offer(first).id}", "Number it")
    assert render(live) =~ "Season 3, episode 7"
  end

  test "Number it puts the episode at its place and clears the offer as the person's", %{
    conn: conn,
    first: first
  } do
    finding = offer(first)

    {:ok, live, _html} = live(conn, ~p"/findings")
    live |> element("#number-#{finding.id}") |> render_click()

    assert position(first) == 3007

    assert %{cleared_by: cleared_by} = Repo.get!(Finding, finding.id)
    refute cleared_by in [nil, Principals.system!().id]

    assert has_element?(live, "#findings-decided", "at season 3, episode 7.")
    assert has_element?(live, "#findings-decided-open", "Open the episode")
  end

  test "Number it on a place another episode holds says so where it can be seen", %{
    conn: conn,
    first: first,
    copy: copy
  } do
    {:ok, live, _html} = live(conn, ~p"/findings")
    live |> element("#number-#{offer(first).id}") |> render_click()
    live |> element("#number-#{offer(copy).id}") |> render_click()

    assert position(copy) == nil
    assert offer(copy).cleared_at == nil

    assert has_element?(
             live,
             "#flash-error",
             "Another episode already holds season 3, episode 7"
           )
  end

  test "Number all numbers each it can and says which it left", %{
    conn: conn,
    first: first,
    copy: copy,
    next: next
  } do
    {:ok, live, _html} = live(conn, ~p"/findings")

    live |> element("#number-group-place-numbered_only_by_file_name") |> render_click()

    assert position(next) == 3008
    assert Enum.sort([position(first), position(copy)]) == [3007, nil]

    assert has_element?(
             live,
             "#findings-decided",
             "You numbered two episodes from their file names. One was left as it was: " <>
               "another episode already holds the place its file name gives."
           )

    assert has_element?(live, @card, "given only by its file name")
    assert has_element?(live, @card, "Season 3, episode 7")
  end

  test "Clear leaves the episode without a place", %{conn: conn, first: first} do
    finding = offer(first)

    {:ok, live, _html} = live(conn, ~p"/findings")
    live |> element("#clear-#{finding.id}") |> render_click()

    assert position(first) == nil
    assert Repo.get!(Finding, finding.id).cleared_at
  end
end
