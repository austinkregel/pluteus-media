defmodule PluteusWeb.NoticesLiveTest do
  @moduledoc """
  The third-party notices, a surface of the interface (spec-10 Annex A.8.1, spec-05 §6.4).

  A.8.1 puts half of the glyph set's licence obligation beside the files and the other
  half in the interface, and a corpus's terms may require its credit be shown where its
  data is used. So what is asserted is that every notice arrives, that every held corpus
  is credited as it requires, and that the chrome reaches the page from every surface
  without stopping what is playing.
  """

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Corpus

  setup %{conn: conn} do
    %{conn: conn |> through_proxy(a_subject()) |> on_a_surface()}
  end

  describe "A.8.1. The notice every vendored thing states" do
    test "each arrives, read from the files that state it", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/notices")

      assert html =~ "Copyright (c) Tailwind Labs, Inc."
      assert html =~ "The above copyright notice and this permission notice shall be included"

      # A.3.5's two self-hosted faces are redistributed by this repository under the OFL,
      # whose own terms require the copyright and licence notice accompany the files. Each
      # face's copyright line is the first line of the licence it ships with, so asserting
      # both licences arrived asserts both notices did.
      assert html =~ "The Roboto Flex Project Authors"
      assert html =~ "Adobe"

      for licence <- ["SIL OPEN FONT LICENSE Version 1.1", "SIL Open Font License, Version 1.1"] do
        assert html =~ licence
      end

      for notice <- PluteusWeb.Notices.all() do
        assert html =~ notice.name
        assert html =~ notice.vendored
      end
    end
  end

  describe "spec-05 §6.4. A corpus the household holds is credited as its terms oblige" do
    test "with its publisher's link, its licence and the snapshot read", %{conn: conn} do
      # GeoNames is CC BY 4.0, and its publisher asks for credit with a link.
      held("geonames", ~D[2026-11-06])

      {:ok, _live, html} = live(conn, ~p"/notices")

      assert html =~ "Data held locally"
      assert html =~ "GeoNames"
      assert html =~ ~s(href="https://www.geonames.org/")
      assert html =~ ~s(href="https://creativecommons.org/licenses/by/4.0/")
      assert html =~ "Creative Commons Attribution 4.0 International"
      assert html =~ "2026-11-06"
    end

    test "with the statement its terms require, word for word", %{conn: conn} do
      # IMDb allows its datasets' non-commercial use on condition that this statement is
      # included; GeoNames requires none, and shows none.
      held("imdb", ~D[2026-11-24])
      held("geonames", ~D[2026-11-24])

      {:ok, live, _html} = live(conn, ~p"/notices")

      assert has_element?(
               live,
               "#notices-corpus-imdb-statement",
               "Information courtesy of IMDb (https://www.imdb.com). Used with permission."
             )

      refute has_element?(live, "#notices-corpus-geonames-statement")
    end

    test "identified by its key, which holds no space", %{conn: conn} do
      # A publisher's name for its data may hold one, and an id holding a space is no id.
      held("open_library", ~D[2026-10-31])

      {:ok, live, _html} = live(conn, ~p"/notices")

      assert has_element?(live, "#notices-corpus-open_library", "Open Library")
    end

    test "and a corpus it does not hold is not", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/notices")

      refute html =~ "Data held locally"
      refute html =~ "geonames.org"
    end
  end

  describe "The notices are reached from every surface, and keep what is playing" do
    # The player is a sticky child of the chrome, which survives a live navigation and
    # nothing else, so whether reaching the notices stops it is a property of the link.
    test "the rail and the surface's foot each reach them by live navigation", %{conn: conn} do
      # A navigation followed leaves the page it was followed from, so each link is
      # followed from a page of its own.
      for link <- ["#rail-notices", "#surface-notices"] do
        {:ok, live, _html} = live(conn, ~p"/everything")

        assert {:error, {:live_redirect, %{to: "/notices"}}} =
                 live |> element(link) |> render_click()
      end
    end

    test "they are drawn inside the chrome, with the player beneath them", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/notices")

      assert has_element?(live, "#shell #notices")
      assert has_element?(live, "#transport-live")
      assert has_element?(live, "#rail-findings")
    end
  end

  describe "§14.1. Every surface is a principal's" do
    test "a request carrying none is refused", %{conn: _conn} do
      conn = get(build_conn(), ~p"/notices")

      assert conn.status == 401
    end
  end

  defp held(corpus, stated_on) do
    corpus
    |> Corpus.begin(stated_on)
    |> Corpus.verified(%{})
    |> Corpus.imported()
  end
end
