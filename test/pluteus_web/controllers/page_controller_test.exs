defmodule PluteusWeb.PageControllerTest do
  use PluteusWeb.ConnCase

  alias Pluteus.Design.Tokens

  test "GET /design renders the design language", %{conn: conn} do
    html = conn |> get(~p"/design") |> html_response(200)

    assert html =~ "The design language"
  end

  test "GET /design shows every sys colour role", %{conn: conn} do
    # The page reads the roles from the token file, so a role added to the language
    # appears here without the template being edited — and this is what says so. A.11
    # makes the `sys` names the public interface, and a role nothing renders is a role
    # nobody sees break.
    html = conn |> get(~p"/design") |> html_response(200)

    roles =
      Tokens.all()
      |> Map.keys()
      |> Enum.filter(&String.starts_with?(&1, "sys.color."))

    for role <- roles do
      variable = role |> String.replace_prefix("sys.", "sys-") |> String.replace(".", "-")

      assert html =~ "var(--#{variable})", "#{role} is not rendered anywhere"
    end
  end

  test "GET /design offers every context, and the two attributes each records", %{conn: conn} do
    # A.10.1 requires the resolved value and the person's intent both be recorded, so
    # that "follow the system" is a third state rather than a lost one. The script is
    # what writes them; this asserts the controls that drive it exist for all five
    # modifiers, since a modifier with no control is one nobody can reach.
    html = conn |> get(~p"/design") |> html_response(200)

    for {modifier, contexts} <- PluteusWeb.Layouts.modifiers() do
      assert html =~ ~s(data-modifier="#{modifier}")

      for context <- contexts do
        assert html =~ ~s(data-context="#{context}")
      end
    end

    assert html =~ ~s|root.setAttribute(`data-${modifier}`, resolve(modifier, intent));|
    assert html =~ ~s|root.setAttribute(`data-${modifier}-intent`, intent);|
  end

  test "GET /notices carries the notice every vendored thing states", %{conn: conn} do
    # A.8.1 puts half of the glyph set's licence obligation beside the files and the
    # other half in the interface, so this page is what the licence requires. The notices
    # are read from the files that state them, and this asserts each one arrived.
    html = conn |> get(~p"/notices") |> html_response(200)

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

  test "GET /notices credits a corpus the household holds, as its terms oblige", %{conn: conn} do
    # spec-05 §6.4: GeoNames is CC BY 4.0, and its publisher asks for credit with a link.
    "geonames"
    |> Pluteus.Corpus.begin(~D[2026-11-06])
    |> Pluteus.Corpus.verified(%{})
    |> Pluteus.Corpus.imported()

    html = conn |> get(~p"/notices") |> html_response(200)

    assert html =~ "Data held locally"
    assert html =~ "GeoNames"
    assert html =~ ~s(href="https://www.geonames.org/")
    assert html =~ ~s(href="https://creativecommons.org/licenses/by/4.0/")
    assert html =~ "Creative Commons Attribution 4.0 International"
    assert html =~ "2026-11-06"
  end

  test "GET /notices shows the statement a corpus's terms require, word for word", %{
    conn: conn
  } do
    # IMDb allows its datasets' non-commercial use on condition that this statement is
    # included; GeoNames requires none, and shows none.
    for corpus <- ["imdb", "geonames"] do
      corpus
      |> Pluteus.Corpus.begin(~D[2026-11-24])
      |> Pluteus.Corpus.verified(%{})
      |> Pluteus.Corpus.imported()
    end

    html = conn |> get(~p"/notices") |> html_response(200)

    assert html =~ ~s(id="notices-corpus-imdb-statement")
    assert html =~ "Information courtesy of IMDb (https://www.imdb.com). Used with permission."
    refute html =~ ~s(id="notices-corpus-geonames-statement")
  end

  test "GET /notices identifies each corpus by its key, which holds no space", %{conn: conn} do
    # A publisher's name for its data may hold one, and an id holding a space is no id.
    "open_library"
    |> Pluteus.Corpus.begin(~D[2026-10-31])
    |> Pluteus.Corpus.verified(%{})
    |> Pluteus.Corpus.imported()

    html = conn |> get(~p"/notices") |> html_response(200)

    assert html =~ ~s(id="notices-corpus-open_library")
    assert html =~ "Open Library"
  end

  test "GET /notices credits no corpus the household does not hold", %{conn: conn} do
    html = conn |> get(~p"/notices") |> html_response(200)

    refute html =~ "Data held locally"
    refute html =~ "geonames.org"
  end

  test "GET /design links to the notices, since a page nothing reaches discharges nothing",
       %{conn: conn} do
    assert conn |> get(~p"/design") |> html_response(200) =~ ~s(href="/notices")
  end

  test "GET /design carries no daisyUI class and no framework marketing", %{conn: conn} do
    # A.10.1 removes daisyUI because its flat named-theme axis cannot express A.1.6's
    # five orthogonal modifiers, and because its component classes bind a component to
    # daisyUI's token names rather than to `sys`, which A.1.4 forbids. A class left
    # behind would render as nothing at all rather than as an error.
    html = conn |> get(~p"/design") |> html_response(200)

    for class <- ~w(btn-primary alert-info card badge base-content base-200 toast) do
      refute html =~ ~s(class="#{class}), "a daisyUI class survives: #{class}"
      refute html =~ " #{class} ", "a daisyUI class survives: #{class}"
    end

    refute html =~ "Peace of mind from prototype to production"
    refute html =~ "phoenixframework.org"
  end
end
