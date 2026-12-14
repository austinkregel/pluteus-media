defmodule Pluteus.Browse.Query do
  @moduledoc """
  What a browse surface is currently showing: a mode, and the facets narrowing it.

  The query is the whole of a surface's state. Every count a surface displays answers how
  many holdings would be left, so each count is taken against the query in hand.

  ## Disjunctive within an axis, conjunctive across them

  Two values on one axis widen: a holding is shown if it is a photograph *or* a scan. Two
  axes narrow: a holding must satisfy both. The count beside a value is what the query
  would hold with that value added to its own axis.

  ## The query is the address

  The query round-trips through URL parameters, so a narrowed surface can be linked to and
  reloaded. Values are comma-separated within an axis; no axis value contains a comma.

  A parameter that names no known axis is not a facet. Paging and format parameters share
  the same map, and they are ignored here.

  A value outside a closed vocabulary is refused.

  The principal is part of the query (§14.3): one principal's consumption is never composed
  with another's. It is not a URL parameter.

  ## A search is one more term over the same selection

  A search term is one more condition over the current selection (spec-10 §9.5). It has no
  values to count. The profile is carried with it, since which names a term may match
  depends on whose names are visible (§7.3).

  A browse address never carries a term: `to_params/1` is the facets alone, and
  `parse_search/1` reads the term (§9.5).
  """

  alias Pluteus.Catalog.Profile
  alias Pluteus.Ingest.Registry
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @enforce_keys [:mode]
  defstruct mode: nil,
            facets: %{},
            principal_id: nil,
            term: nil,
            profile: nil,
            continued: nil

  @typedoc """
  `continued` is the holdings Continue lists, in its order. Where it is nil they are read
  when needed.
  """
  @type t :: %__MODULE__{
          mode: String.t(),
          facets: %{String.t() => [String.t()]},
          principal_id: Ecto.UUID.t() | nil,
          term: String.t() | nil,
          profile: Profile.t() | nil,
          continued: [Ecto.UUID.t()] | nil
        }

  @typedoc """
  Why a request named no query this release can answer.
  """
  @type refusal ::
          {:unknown_mode, String.t()}
          | {:unknown_category, String.t()}
          | {:not_a_year, String.t()}
          | {:not_a_day, String.t()}
          | {:inert_axis, String.t()}
          | {:not_looked, String.t()}
          | {:no_absence, String.t()}

  # The axes a query may narrow on. A request naming any other axis is refused before
  # anything tries to answer it.
  @narrowable ~w(category decade year arrived person place)

  # What a work recording nothing on an axis carries there, as `Pluteus.Browse.Entries`
  # counts and narrows it. A category is refused against a closed vocabulary, and this is
  # the one value outside it that names something.
  @none "none"

  @doc """
  The axes a query may narrow on. The rest are named and inert.
  """
  @spec narrowable_axes() :: [String.t()]
  def narrowable_axes, do: @narrowable

  @doc """
  The query a mode and a request's parameters name.

  Parameters the facet axes do not name are left alone, so a surface may carry its own
  without them reaching the query.
  """
  @spec parse(String.t(), map()) :: {:ok, t()} | {:error, refusal()}
  def parse(mode, params) do
    with :ok <- known_mode(mode),
         {:ok, facets} <- facets(params) do
      {:ok, %__MODULE__{mode: mode, facets: facets}}
    end
  end

  @doc """
  The search a request's parameters name: the term in `q`, over the selection of the mode
  in `in`, narrowed by the facets beside them.

  The mode defaults to Everything, because a search reached from no mode — from an
  entity page, say — is a search of the whole catalogue. A request naming no term is a
  search not yet asked, which the surface answers by offering the field.
  """
  @spec parse_search(map()) :: {:ok, t()} | {:error, refusal()}
  def parse_search(params) do
    with {:ok, query} <- parse(Map.get(params, "in", "everything"), params) do
      {:ok, search(query, params["q"])}
    end
  end

  @doc """
  The same selection searched for a term. Surrounding space is not part of what anybody
  typed, and a term of nothing is no term.
  """
  @spec search(t(), String.t() | nil) :: t()
  def search(%__MODULE__{} = query, nil), do: %{query | term: nil}

  def search(%__MODULE__{} = query, term) when is_binary(term) do
    case String.trim(term) do
      "" -> %{query | term: nil}
      term -> %{query | term: term}
    end
  end

  @doc """
  The parameters a query is carried by, which is what a link to it holds.

  An axis narrowing nothing is absent, not empty.
  """
  @spec to_params(t()) :: %{String.t() => String.t()}
  def to_params(%__MODULE__{facets: facets}) do
    for {axis, [_one | _more] = values} <- facets,
        into: %{},
        do: {axis, Enum.join(Enum.sort(values), ",")}
  end

  @doc """
  The parameters a search is carried by: the facets, the term, and the mode it searches
  within where that is not Everything.
  """
  @spec search_params(t()) :: %{String.t() => String.t()}
  def search_params(%__MODULE__{} = query) do
    query
    |> to_params()
    |> then(&if query.term, do: Map.put(&1, "q", query.term), else: &1)
    |> then(&if query.mode == "everything", do: &1, else: Map.put(&1, "in", query.mode))
  end

  @doc """
  The same query with one more value on an axis. Adding one it already carries changes
  nothing, so a chip rendered twice cannot narrow twice.
  """
  @spec narrow(t(), String.t(), String.t()) :: t()
  def narrow(%__MODULE__{} = query, axis, value) do
    put(query, axis, Enum.uniq([value | Map.get(query.facets, axis, [])]))
  end

  @doc """
  The same query with one value gone from an axis.

  Removes one value, not the axis: a surface narrowed to two decades and one category
  loses the decade removed and keeps the other.
  """
  @spec widen(t(), String.t(), String.t()) :: t()
  def widen(%__MODULE__{} = query, axis, value) do
    put(query, axis, List.delete(Map.get(query.facets, axis, []), value))
  end

  @doc """
  The same mode with nothing narrowing it.

  What a narrowed surface counts against to say how much of the whole it is showing.
  """
  @spec unnarrowed(t()) :: t()
  def unnarrowed(%__MODULE__{} = query), do: %{query | facets: %{}, term: nil}

  @doc """
  The same query with one axis carrying nothing.

  What a facet's own counts are computed over: the axis's narrowing is removed.
  """
  @spec without(t(), String.t()) :: t()
  def without(%__MODULE__{} = query, axis), do: put(query, axis, [])

  @doc """
  Every value a query carries, as `{axis, value}` pairs in a stable order. What the
  "Narrowed by" chips are rendered from.
  """
  @spec narrowings(t()) :: [{String.t(), String.t()}]
  def narrowings(%__MODULE__{facets: facets}) do
    for axis <- Enum.sort(Map.keys(facets)),
        value <- Enum.sort(Map.fetch!(facets, axis)),
        do: {axis, value}
  end

  @doc """
  Whether anything narrows this query.
  """
  @spec narrowed?(t()) :: boolean()
  def narrowed?(%__MODULE__{} = query), do: narrowings(query) != [] or query.term != nil

  @doc """
  The values a query carries on one axis.
  """
  @spec on(t(), String.t()) :: [String.t()]
  def on(%__MODULE__{facets: facets}, axis), do: Map.get(facets, axis, [])

  # An axis carries a set: values are stored sorted.
  defp put(%__MODULE__{} = query, axis, values) do
    case Enum.sort(values) do
      [] -> %{query | facets: Map.delete(query.facets, axis)}
      values -> %{query | facets: Map.put(query.facets, axis, values)}
    end
  end

  defp known_mode(mode) do
    if mode in Surfaces.browse_modes(), do: :ok, else: {:error, {:unknown_mode, mode}}
  end

  defp facets(params) do
    axes = Surfaces.facets() ++ Surfaces.own_narrowings()

    Enum.reduce_while(axes, {:ok, %{}}, fn axis, {:ok, taken} ->
      case values(axis, params[axis]) do
        {:ok, []} -> {:cont, {:ok, taken}}
        {:ok, values} -> {:cont, {:ok, Map.put(taken, axis, values)}}
        {:error, refusal} -> {:halt, {:error, refusal}}
      end
    end)
  end

  defp values(_axis, nil), do: {:ok, []}

  defp values(axis, stated) when is_binary(stated) do
    stated
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.sort()
    |> admissible(axis)
  end

  # A category outside the registry is a malformed request. A decade or person value that
  # names nothing selects nothing: the surface is empty.
  defp admissible(values, "category") do
    case Enum.reject(values, &(&1 == @none or &1 in Registry.recordable_categories())) do
      [] -> {:ok, values}
      [unknown | _rest] -> {:error, {:unknown_category, unknown}}
    end
  end

  # A year or day spelled otherwise is a malformed request.
  defp admissible(values, "year") do
    case Enum.reject(values, &String.match?(&1, ~r/\A\d{4}\z/)) do
      [] -> {:ok, values}
      [malformed | _rest] -> {:error, {:not_a_year, malformed}}
    end
  end

  defp admissible(values, "arrived") do
    case Enum.reject(values, &day?/1) do
      [] -> {:ok, values}
      [malformed | _rest] -> {:error, {:not_a_day, malformed}}
    end
  end

  # The looked axis narrows only to holdings the person has not looked at.
  defp admissible(values, "looked") do
    case Enum.reject(values, &(&1 == "no")) do
      [] -> {:ok, values}
      [stated | _rest] -> {:error, {:not_looked, stated}}
    end
  end

  # The absence is not an identifier, so it is refused for the person axis.
  defp admissible(values, "person") do
    if @none in values, do: {:error, {:no_absence, "person"}}, else: {:ok, values}
  end

  defp admissible(_values, axis) when axis not in @narrowable do
    {:error, {:inert_axis, axis}}
  end

  defp admissible(values, _identifiers), do: {:ok, values}

  defp day?(value) do
    String.match?(value, ~r/\A\d{4}-\d{2}-\d{2}\z/) and
      match?({:ok, _day}, Date.from_iso8601(value))
  end
end
