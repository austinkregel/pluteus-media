defmodule Pluteus.Browse.Counts do
  @moduledoc """
  What each facet value would leave a surface holding.

  A count is computed against the current query. The number beside a value is the size of
  the query a person would be looking at *after* selecting it, not a distribution over the
  catalog or over the query.

  Values within an axis are disjunctive, so selecting one widens that axis and leaves the
  others alone. Each axis's counts are computed over the query with that axis's own
  narrowing removed.

  Nothing is cached.

  ## How the counts are computed

  A work carries exactly one effective category, so the counts over that axis partition
  the selection, and one `group_by` gives every value. The axes share that query:
  `Pluteus.Browse.Entries.distributions/2` states it once and the branches read it.

  `held` is the size of the query the caller already has. It is not computed again.

      count(value) = (the query's own size, where the axis already narrows)
                   + (the value's own share, where the value is not already selected)

  With nothing selected on the axis the first term is nought and a value's count is its
  own share. With something selected, selecting another value adds its share to what is
  already held, and selecting one already held changes nothing.

  ## Inert axes

  An axis this release takes no facet on is reported inert, with its reason. This differs
  from an axis the catalog has no values for.
  """

  alias Pluteus.Browse.Entries
  alias Pluteus.Browse.Query
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @typedoc """
  A facet's answer: the values it offers with what each would leave held, or the reason
  it offers none.
  """
  @type facet :: {:available, [{String.t(), non_neg_integer()}]} | {:inert, String.t()}

  @doc """
  Every facet axis, with what each of its values would leave the surface holding.

  `held` is how many the query holds as it stands, which is what selecting a value adds
  to.
  """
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

  # What a value adds is its share of the selection its own axis does not narrow, less
  # whatever that selection already holds, which is what `distributions/2` counts.
  #
  # Subtracting is needed for an axis a work can carry twice: a work in two decades, one of
  # them selected, is already held.
  #
  # With no value of this axis selected, every work the surface holds is accounted for by
  # some value of it, so each value's share is its count.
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

  # The holdings themselves do not record this. Revisit when they do.
  defp inert("language"), do: "None of these say what language they are in."
end
