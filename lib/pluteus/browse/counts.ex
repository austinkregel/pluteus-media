defmodule Pluteus.Browse.Counts do
  @moduledoc "What each facet value would leave a surface holding."

  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @typedoc "A facet's values with what each would leave held, or the reason it offers none."
  @type facet :: {:available, [{String.t(), non_neg_integer()}]} | {:inert, String.t()}

  @doc "Every facet axis, with what each of its values would leave the surface holding."
  @spec for_query(Query.t(), non_neg_integer()) :: %{String.t() => facet()}
  def for_query(%Query{} = browse, held) do
    adds = Entries.distributions(Entries.narrowable_axes(), browse)

    for axis <- Surfaces.facets(), into: %{}, do: {axis, facet(axis, browse, adds, held)}
  end

  defp facet(axis, browse, adds, held) do
    if axis in Entries.narrowable_axes(),
      do: {:available, counted(axis, browse, Map.get(adds, axis, %{}), held)},
      else: {:inert, inert(axis)}
  end

  defp counted(axis, browse, adds, held) do
    selected = Query.on(browse, axis)
    already = if selected == [], do: 0, else: held

    (Map.keys(adds) ++ selected)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn value ->
      own = if value in selected, do: 0, else: Map.get(adds, value, 0)

      {value, already + own}
    end)
  end

  defp inert("language"), do: "No language recorded"
end
