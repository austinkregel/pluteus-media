defmodule Pluteus.Sets do
  @moduledoc "The sets the household keeps holdings in, and putting holdings into one."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Aggregation
  alias Pluteus.Catalog.Category
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Repo
  alias Pluteus.Representation.ComposedName

  @typedoc "A set as it is offered: its work, its name and the members it arranges."
  @type t :: %{id: Ecto.UUID.t(), name: String.t(), members: [Ecto.UUID.t()]}

  @doc "Every live set the household made, by name, with the works it arranges in order."
  @spec all(Profile.t()) :: [t()]
  def all(%Profile{} = profile) do
    rows =
      Repo.all(
        from a in Aggregation,
          join: gathering in Expression,
          on: gathering.id == a.aggregating_expression_id,
          join: gathered in Expression,
          on: gathered.id == a.aggregated_expression_id,
          where: gathering.work_id not in subquery(categorized()),
          where: gathering.work_id not in subquery(recycled()),
          where: gathering.work_id not in subquery(purged()),
          where: gathered.work_id not in subquery(recycled()),
          where: gathered.work_id not in subquery(purged()),
          order_by: [asc_nulls_last: a.arrangement, asc: gathered.id],
          select: {gathering.work_id, gathered.work_id}
      )

    members = Enum.group_by(rows, &elem(&1, 0), &elem(&1, 1))
    names = names(Map.keys(members), profile)

    members
    |> Enum.map(fn {id, works} -> %{id: id, name: Map.fetch!(names, id), members: works} end)
    |> Enum.sort_by(&{String.downcase(&1.name), &1.id})
  end

  @doc "The works carrying a category."
  @spec categorized() :: Ecto.Query.t()
  def categorized,
    do: from(c in Category, where: c.scheme == ^Place.category_scheme(), select: c.res_id)

  @doc "Puts the works given at the end of a set, in the order given, attributed to the principal."
  @spec add(Ecto.UUID.t(), Ecto.UUID.t(), [Ecto.UUID.t()]) ::
          {:ok, %{added: [Ecto.UUID.t()], already: [Ecto.UUID.t()]}}
          | {:error, {:several_versions, Ecto.UUID.t()}}
  def add(principal_id, set_id, work_ids) do
    with {:ok, members} <- members(work_ids) do
      attributed(principal_id, fn -> arranged(gathering!(set_id), members) end)
    end
  end

  @doc "Makes a set named as given, and puts the works given in it in the order given."
  @spec make(Ecto.UUID.t(), String.t(), [Ecto.UUID.t()]) ::
          {:ok, Ecto.UUID.t()} | {:error, :unnamed | {:several_versions, Ecto.UUID.t()}}
  def make(principal_id, name, work_ids) do
    with {:ok, name} <- named(name),
         {:ok, members} <- members(work_ids) do
      attributed(principal_id, fn -> made(name, members) end)
    end
  end

  defp made(name, members) do
    {:ok, %{work: work, expression: expression}} =
      Catalog.create_work(%{nomen_string: name, provenance: :local})

    %{added: _added, already: []} = arranged(expression.id, members)
    work.id
  end

  defp attributed(principal_id, write),
    do: Actor.as(principal_id, fn -> Repo.transaction(write) end)

  defp named(name) do
    case name |> String.trim() |> String.normalize(:nfc) do
      "" -> {:error, :unnamed}
      said -> {:ok, said}
    end
  end

  defp members(work_ids) do
    Enum.reduce_while(work_ids, {:ok, []}, fn work_id, {:ok, held} ->
      case Catalog.expressions_of(work_id) do
        [expression] -> {:cont, {:ok, held ++ [{work_id, expression.id}]}}
        [_ | _] -> {:halt, {:error, {:several_versions, work_id}}}
      end
    end)
  end

  defp gathering!(set_id) do
    [gathering] =
      Repo.all(
        from a in Aggregation,
          join: e in Expression,
          on: e.id == a.aggregating_expression_id,
          where: e.work_id == ^set_id,
          distinct: true,
          select: a.aggregating_expression_id
      )

    gathering
  end

  defp arranged(gathering, members) do
    held =
      Repo.all(
        from a in Aggregation,
          where: a.aggregating_expression_id == ^gathering,
          select: {a.aggregated_expression_id, a.arrangement}
      )

    present = MapSet.new(held, &elem(&1, 0))
    last = held |> Enum.map(&elem(&1, 1)) |> Enum.reject(&is_nil/1) |> Enum.max(fn -> 0 end)

    {added, already} = Enum.split_with(members, fn {_work, e} -> e not in present end)

    added
    |> Enum.with_index(last + 1)
    |> Enum.each(fn {{_work, expression}, position} ->
      {:ok, _} = Catalog.aggregate(gathering, expression)
      1 = Catalog.arrange(gathering, expression, position)
    end)

    %{added: Enum.map(added, &elem(&1, 0)), already: Enum.map(already, &elem(&1, 0))}
  end

  defp recycled, do: from(r in RecycledRes, select: r.res_id)
  defp purged, do: from(t in Tombstone, select: t.res_id)

  defp names(ids, profile) do
    resolved = Resolution.resolve_many(ids, profile)
    unnamed = Repo.all(from r in Res, where: r.id in ^(ids -- Map.keys(resolved)))
    composed = ComposedName.for_many(unnamed, profile)

    Map.new(ids, fn id ->
      {id, if(resolved[id], do: resolved[id].nomen_string, else: Map.fetch!(composed, id))}
    end)
  end
end
