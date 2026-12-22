defmodule Pluteus.Presentation.Tiles do
  @moduledoc "A tiled pyramid for an image too large to serve whole."

  alias Pluteus.Presentation.Registry
  alias Pluteus.Storage

  @doc "Whether an image is above the tiling threshold."
  @spec tiled?(pos_integer(), pos_integer()) :: boolean()
  def tiled?(width, height),
    do: width * height > Map.fetch!(Registry.tiling(), "threshold_pixels")

  @doc "Writes a pyramid of the image at `source` to `target`, as a zip."
  @spec build(String.t(), String.t()) :: :ok | {:error, String.t(), map()}
  def build(source, target) do
    path = Storage.path(target)
    File.mkdir_p!(Path.dirname(path))

    tiling = Registry.tiling()

    args = [
      "dzsave",
      Storage.path(source),
      path,
      "--layout",
      "iiif3",
      "--tile-size",
      Integer.to_string(Map.fetch!(tiling, "tile_size")),
      "--suffix",
      ".jpg"
    ]

    case System.cmd("vips", args, stderr_to_stdout: true, env: [{"VIPS_CONCURRENCY", "2"}]) do
      {_output, 0} -> :ok
      {output, status} -> {:error, "pyramid_not_built", %{status: status, output: output}}
    end
  end

  @doc "One entry of a pyramid, by the path the IIIF image grammar names it with."
  @spec entry(String.t(), String.t(), String.t()) ::
          {:ok, binary(), String.t()} | {:error, :no_such_tile}
  def entry(location, path, identifier) do
    archive = Storage.path(location)

    case :zip.extract(String.to_charlist(archive), [
           :memory,
           {:file_list, [String.to_charlist(inside(location, path))]}
         ]) do
      {:ok, [{_name, bytes}]} -> {:ok, rewritten(path, bytes, identifier), media_type(path)}
      _absent -> {:error, :no_such_tile}
    end
  end

  @doc "The information document a pyramid carries, with the given identifier."
  @spec information(String.t(), String.t()) :: {:ok, map()} | {:error, :no_such_tile}
  def information(location, identifier) do
    case entry(location, "info.json", identifier) do
      {:ok, bytes, _media_type} -> {:ok, Jason.decode!(bytes)}
      error -> error
    end
  end

  @doc "A region in the IIIF image grammar's percentage form, from the deep link's."
  @spec pct(String.t()) :: String.t() | :error
  def pct("percent:" <> numbers), do: as("pct:", numbers)
  def pct(_not_a_percentage_region), do: :error

  @doc "The same region, back the other way."
  @spec xywh(String.t()) :: String.t() | :error
  def xywh("pct:" <> numbers), do: as("percent:", numbers)
  def xywh(_not_a_percentage_region), do: :error

  defp as(prefix, numbers) do
    case numbers |> String.split(",") |> Enum.map(&Float.parse(String.trim(&1))) do
      [{_, ""}, {_, ""}, {_, ""}, {_, ""}] = parsed ->
        prefix <> Enum.map_join(parsed, ",", fn {value, _rest} -> to_string(value) end)

      _not_four_numbers ->
        :error
    end
  end

  defp inside(location, path), do: Path.join(stem(location), path)

  defp stem(location), do: location |> Path.basename() |> Path.rootname()

  defp rewritten("info.json", bytes, identifier) do
    bytes
    |> Jason.decode!()
    |> Map.put("id", identifier)
    |> Map.put("extraFeatures", ["regionByPct", "sizeByW"])
    |> Jason.encode!()
  end

  defp rewritten(_tile, bytes, _identifier), do: bytes

  defp media_type("info.json"), do: "application/json"
  defp media_type(_tile), do: "image/jpeg"
end
