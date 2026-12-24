defmodule Pluteus.Matching.Places do
  @moduledoc "What a photograph's coordinate supports, given the populated places near it."

  alias Pluteus.Corpus.Gazetteer
  alias Pluteus.Exif

  @typedoc "A place by the codes that name it, at the granularity it was decided at."
  @type place ::
          {:locality, Gazetteer.neighbour()}
          | {:region, %{country_code: String.t(), admin1_code: String.t()}}
          | {:country, %{country_code: String.t()}}

  @typedoc "What a coordinate supports: the place recorded, and the finer one raised."
  @type answer :: %{recorded: place() | nil, candidate: place() | nil}

  @doc "What a position supports, given its neighbours nearest first and the thresholds."
  @spec answer(Exif.position(), [Gazetteer.neighbour()], %{
          locality_accuracy_metres: number(),
          locality_within_metres: number()
        }) :: answer()
  def answer(_position, [], _thresholds), do: %{recorded: nil, candidate: nil}

  def answer(position, [nearest | _] = neighbours, thresholds) do
    near_enough = nearest.metres <= thresholds.locality_within_metres

    cond do
      precise?(position, thresholds) and near_enough ->
        %{recorded: {:locality, nearest}, candidate: nil}

      region = shared_region(neighbours) ->
        %{recorded: region, candidate: if(near_enough, do: {:locality, nearest})}

      country = shared_country(neighbours) ->
        %{recorded: country, candidate: region_of(nearest)}

      true ->
        %{recorded: nil, candidate: country_of(nearest)}
    end
  end

  defp precise?(%{accuracy: nil}, _thresholds), do: false

  defp precise?(%{accuracy: metres}, %{locality_accuracy_metres: bound}),
    do: metres <= bound

  defp shared_region(neighbours) do
    case neighbours |> Enum.map(&{&1.country_code, &1.admin1_code}) |> Enum.uniq() do
      [{country, admin1}] when is_binary(country) and is_binary(admin1) ->
        {:region, %{country_code: country, admin1_code: admin1}}

      _not_one ->
        nil
    end
  end

  defp shared_country(neighbours) do
    case neighbours |> Enum.map(& &1.country_code) |> Enum.uniq() do
      [country] when is_binary(country) -> {:country, %{country_code: country}}
      _not_one -> nil
    end
  end

  defp region_of(%{country_code: country, admin1_code: admin1})
       when is_binary(country) and is_binary(admin1),
       do: {:region, %{country_code: country, admin1_code: admin1}}

  defp region_of(_without_one), do: nil

  defp country_of(%{country_code: country}) when is_binary(country),
    do: {:country, %{country_code: country}}

  defp country_of(_without_one), do: nil
end
