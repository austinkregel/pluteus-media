defmodule Pluteus.Design.World do
  @moduledoc """
  The outline of the world's land and its great lakes, which a map of places is drawn
  over ([spec-10] §9.2, which shows places "as a list and as a map").

  Natural Earth's land and lakes at 1:110 million, vendored at the release
  `mix world.vendor` pins, so a map is drawn here and nothing is asked of anyone else to
  draw it: a place a household's photographs were taken at is the sharpest disclosure
  there is (§14), and a map that fetched tiles of it would be telling a tile server where
  the household goes. Natural Earth is in the public domain.

  The lakes are drawn because the land alone leaves a lake region a shapeless block: a
  place in Michigan is found by the lakes around it.

  The projection is equirectangular — a degree of longitude is as wide as a degree of
  latitude — in a frame of degrees with north up: longitude runs from -180 to 180 and
  the frame's y is latitude negated, so a place is at `{longitude, -latitude}` and needs
  nothing else to be placed on the outline.
  """

  @version "5.1.2"
  @files ["ne_110m_land.geojson", "ne_110m_lakes.geojson"]

  @doc """
  The Natural Earth release vendored.
  """
  @spec version() :: String.t()
  def version, do: @version

  @doc """
  The files vendored, as the release names them.
  """
  @spec files() :: [String.t()]
  def files, do: @files

  @doc """
  Where the vendored outlines and their manifest are.
  """
  @spec root() :: Path.t()
  def root, do: Application.app_dir(:pluteus, "priv/maps/natural-earth")

  [land, lakes] =
    for file <- @files do
      outline = Path.join(Application.app_dir(:pluteus, "priv/maps/natural-earth"), file)
      @external_resource outline

      # Each ring of each polygon as one subpath, to a tenth of a degree: about eleven
      # kilometres at the equator, which is finer than the outline was drawn at.
      for feature <- outline |> File.read!() |> Jason.decode!() |> Map.fetch!("features"),
          polygon <-
            (case feature["geometry"] do
               %{"type" => "Polygon", "coordinates" => rings} -> [rings]
               %{"type" => "MultiPolygon", "coordinates" => polygons} -> polygons
             end),
          ring <- polygon,
          into: "" do
        [first | rest] =
          Enum.map(ring, fn [longitude, latitude | _altitude] ->
            "#{Float.round(longitude / 1, 1)},#{Float.round(-latitude / 1, 1)}"
          end)

        "M" <> first <> Enum.map_join(rest, &("L" <> &1)) <> "Z"
      end
    end

  @land land
  @lakes lakes

  @doc """
  The land, as SVG path data in the frame of degrees.
  """
  @spec land() :: String.t()
  def land, do: @land

  @doc """
  The great lakes, as SVG path data in the frame of degrees, drawn over the land.
  """
  @spec lakes() :: String.t()
  def lakes, do: @lakes
end
