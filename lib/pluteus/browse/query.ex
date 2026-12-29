defmodule Pluteus.Browse.Query do
  @moduledoc "What a browse surface is showing: a mode, and the facets narrowing it."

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

  @typedoc "The surface's query, with the holdings Continue lists where already read."
  @type t :: %__MODULE__{
          mode: String.t(),
          facets: %{String.t() => [String.t()]},
          principal_id: Ecto.UUID.t() | nil,
          term: String.t() | nil,
          profile: Profile.t() | nil,
          continued: [Ecto.UUID.t()] | nil
        }

  @typedoc "Why a request named no query this release can answer."
  @type refusal ::
          {:unknown_mode, String.t()}
          | {:unknown_category, String.t()}
          | {:not_a_year, String.t()}
          | {:not_a_day, String.t()}
          | {:inert_axis, String.t()}
          | {:not_looked, String.t()}
          | {:no_absence, String.t()}

  @narrowable ~w(category decade year arrived person place)

  @none "none"

  @doc "The axes a query may narrow on."
  @spec narrowable_axes() :: [String.t()]
  def narrowable_axes, do: @narrowable

  @doc "The query a mode and a request's parameters name."
  @spec parse(String.t(), map()) :: {:ok, t()} | {:error, refusal()}
  def parse(mode, params) do
    with :ok <- known_mode(mode),
         {:ok, facets} <- facets(params) do
      {:ok, %__MODULE__{mode: mode, facets: facets}}
    end
  end

  @doc "The search a request's parameters name, over the selection of its mode."
  @spec parse_search(map()) :: {:ok, t()} | {:error, refusal()}
  def parse_search(params) do
    with {:ok, query} <- parse(Map.get(params, "in", "everything"), params) do
      {:ok, search(query, params["q"])}
    end
  end

  @doc "The same selection searched for a term."
  @spec search(t(), String.t() | nil) :: t()
  def search(%__MODULE__{} = query, nil), do: %{query | term: nil}

  def search(%__MODULE__{} = query, term) when is_binary(term) do
    case String.trim(term) do
      "" -> %{query | term: nil}
      term -> %{query | term: term}
    end
  end

  @doc "The parameters a query is carried by, as a link holds them."
  @spec to_params(t()) :: %{String.t() => String.t()}
  def to_params(%__MODULE__{facets: facets}) do
    for {axis, [_one | _more] = values} <- facets,
        into: %{},
        do: {axis, Enum.join(Enum.sort(values), ",")}
  end

  @doc "The parameters a search is carried by."
  @spec search_params(t()) :: %{String.t() => String.t()}
  def search_params(%__MODULE__{} = query) do
    query
    |> to_params()
    |> then(&if query.term, do: Map.put(&1, "q", query.term), else: &1)
    |> then(&if query.mode == "everything", do: &1, else: Map.put(&1, "in", query.mode))
  end

  @doc "The same query with one more value on an axis."
  @spec narrow(t(), String.t(), String.t()) :: t()
  def narrow(%__MODULE__{} = query, axis, value) do
    put(query, axis, Enum.uniq([value | Map.get(query.facets, axis, [])]))
  end

  @doc "The same query with one value gone from an axis."
  @spec widen(t(), String.t(), String.t()) :: t()
  def widen(%__MODULE__{} = query, axis, value) do
    put(query, axis, List.delete(Map.get(query.facets, axis, []), value))
  end

  @doc "The same mode with nothing narrowing it."
  @spec unnarrowed(t()) :: t()
  def unnarrowed(%__MODULE__{} = query), do: %{query | facets: %{}, term: nil}

  @doc "The same query with one axis carrying nothing."
  @spec without(t(), String.t()) :: t()
  def without(%__MODULE__{} = query, axis), do: put(query, axis, [])

  @doc "Every value a query carries, as {axis, value} pairs in a stable order."
  @spec narrowings(t()) :: [{String.t(), String.t()}]
  def narrowings(%__MODULE__{facets: facets}) do
    for axis <- Enum.sort(Map.keys(facets)),
        value <- Enum.sort(Map.fetch!(facets, axis)),
        do: {axis, value}
  end

  @doc "Whether anything narrows this query."
  @spec narrowed?(t()) :: boolean()
  def narrowed?(%__MODULE__{} = query), do: narrowings(query) != [] or query.term != nil

  @doc "Whether this is the gateway: everything, with nothing narrowing it."
  @spec gateway?(t()) :: boolean()
  def gateway?(%__MODULE__{} = query), do: query.mode == "everything" and not narrowed?(query)

  @doc "The values a query carries on one axis."
  @spec on(t(), String.t()) :: [String.t()]
  def on(%__MODULE__{facets: facets}, axis), do: Map.get(facets, axis, [])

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

  defp admissible(values, "category") do
    case Enum.reject(values, &(&1 == @none or &1 in Registry.recordable_categories())) do
      [] -> {:ok, values}
      [unknown | _rest] -> {:error, {:unknown_category, unknown}}
    end
  end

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

  defp admissible(values, "looked") do
    case Enum.reject(values, &(&1 == "no")) do
      [] -> {:ok, values}
      [stated | _rest] -> {:error, {:not_looked, stated}}
    end
  end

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
