defmodule Pluteus.Design.World do
  @moduledoc "The outline of the world's land and great lakes that a map of places is drawn over."

  @version "5.1.2"
  @files ["ne_110m_land.geojson", "ne_110m_lakes.geojson"]

  @doc "The Natural Earth release vendored."
  @spec version() :: String.t()
  def version, do: @version

  @doc "The files vendored, as the release names them."
  @spec files() :: [String.t()]
  def files, do: @files

  @doc "Where the vendored outlines and their manifest are."
  @spec root() :: Path.t()
  def root, do: Application.app_dir(:pluteus, "priv/maps/natural-earth")

  [land, lakes] =
    for file <- @files do
      outline = Path.join(Application.app_dir(:pluteus, "priv/maps/natural-earth"), file)
      @external_resource outline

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

  @doc "The land, as SVG path data in the frame of degrees."
  @spec land() :: String.t()
  def land, do: @land

  @doc "The great lakes, as SVG path data in the frame of degrees."
  @spec lakes() :: String.t()
  def lakes, do: @lakes
end
