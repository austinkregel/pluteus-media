defmodule PluteusWeb.Browser.PlacesTest do
  @moduledoc """
  [spec-10] §9.2's Places as a browser draws it: the map is the land, and each place of
  capture is on it where the gazetteer the household holds says it is.

  What is asserted is the drawing, which no rendered markup carries: that the frame holds
  land rather than open sea, and that a place's marker lies inside the map rather than
  off its edge, where a projection got wrong would put it.
  """

  use PluteusWeb.BrowserCase

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Corpus.Repo, as: CorpusRepo
  alias Pluteus.Ingest.Place
  alias Pluteus.Matching.PlaceKey
  alias Pluteus.Principals
  alias Pluteus.Repo

  @grand_rapids {42.96336, -85.66809}

  describe "§9.2. Places, as a map" do
    test "the land is drawn, and the place of capture is on it inside the map" do
      place = captured!()
      browser = open!("/places")

      %{"x" => left, "y" => top, "width" => width, "height" => height} =
        Browser.box(browser, "#places-map svg")

      %{"x" => x, "y" => y, "width" => marker, "height" => _} =
        Browser.box(browser, "#places-map-#{place}")

      assert marker > 0, "the marker is not drawn"
      assert x >= left and x + marker <= left + width, "the marker is off the map's sides"
      assert y >= top and y + marker <= top + height, "the marker is off the map's top or foot"

      # The point at the middle of the marker is land, which a frame around Michigan is
      # mostly made of; a projection flipped or offset would put it in the sea or off the
      # outline entirely.
      on_land =
        Browser.evaluate(browser, """
        const svg = document.querySelector("#places-map svg");
        const [land, lakes] = svg.querySelectorAll("path");
        const marker = document.querySelector("#places-map-#{place}");
        const point = svg.createSVGPoint();
        point.x = Number(marker.getAttribute("cx"));
        point.y = Number(marker.getAttribute("cy"));
        return land.isPointInFill(point) && !lakes.isPointInFill(point);
        """)

      assert on_land, "Grand Rapids is drawn off the land"
    end
  end

  # A photograph made in Grand Rapids, which the gazetteer places.
  defp captured! do
    {latitude, longitude} = @grand_rapids

    CorpusRepo.query!(
      """
      INSERT INTO geonames.places
        (geonameid, name, latitude, longitude, feature_class, feature_code, country_code)
      VALUES (4994358, 'Grand Rapids', $1, $2, 'P', 'PPL', 'US')
      """,
      [latitude, longitude]
    )

    Actor.as(Principals.system!().id, fn ->
      {:ok, %{work: work}} =
        Catalog.create_work(%{nomen_string: "A photograph", provenance: :automatic})

      {:ok, _} =
        Catalog.categorize(work.id, Place.category_scheme(), "photograph", :automatic)

      {:ok, %{res: place}} =
        Catalog.create_named_res(:place, %{nomen_string: "Grand Rapids", provenance: :automatic})

      {:ok, _} = Catalog.associate(work.id, place.id, "place-of-capture", :automatic)
      Repo.insert!(%PlaceKey{geonameid: 4_994_358, place_id: place.id})

      place.id
    end)
  end
end
