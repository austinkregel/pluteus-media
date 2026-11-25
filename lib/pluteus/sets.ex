defmodule Pluteus.Sets do
  @moduledoc """
  The sets the household keeps holdings in, and putting holdings into one ([spec-10] §9.2's
  Sets mode, §8.3's arrangement).

  A set is a work whose expression aggregates others (LRM-R25): it selects and arranges
  them, and they do not become part of it. Each member keeps the place its arrangement
  gives it, so a member added goes after the last one, and the order several are added in
  is the order they were given in. A holding already in the set keeps the place it has.

  A holding is put in a set as its one expression. A work realized by several — a song
  with a live recording beside the studio one — does not say which of them belongs in the
  set, so it is refused saying so rather than having one chosen for it.

  A new set is made the way every work is (spec-01 §6.2: a work, its expression and a
  manifestation together), named by the household, and filled in the same transaction.
  """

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

  @doc """
  Every live set the household made, by name, each with the works it arranges in their
  order.

  A release, a series and a podcast arrange their members too, but what they gather is
  what their files say they hold, and each is presented by a surface of its own; a person
  adds holdings to a set of their own making. Placement categorizes every grouping it
  makes and a set the household makes carries no category, so that is what tells them
  apart.
  """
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

  @doc """
  The works carrying a category (spec-04 §6.3). Placement categorizes every grouping it
  makes and a set the household makes carries none, so an aggregating work among these
  is a release, a series or a podcast and one outside them is a set.
  """
  @spec categorized() :: Ecto.Query.t()
  def categorized,
    do: from(c in Category, where: c.scheme == ^Place.category_scheme(), select: c.res_id)

  @doc """
  Puts the works given at the end of a set, in the order given, attributed to the
  principal. A work already in it keeps its place and is answered among `already`.
  """
  @spec add(Ecto.UUID.t(), Ecto.UUID.t(), [Ecto.UUID.t()]) ::
          {:ok, %{added: [Ecto.UUID.t()], already: [Ecto.UUID.t()]}}
          | {:error, {:several_versions, Ecto.UUID.t()}}
  def add(principal_id, set_id, work_ids) do
    with {:ok, members} <- members(work_ids) do
      attributed(principal_id, fn -> arranged(gathering!(set_id), members) end)
    end
  end

  @doc """
  Makes a set named as the household names it, and puts the works given in it in the
  order given, attributed to the principal. A name that says nothing is refused.
  """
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

  # The principal's, and all of it or none of it.
  defp attributed(principal_id, write),
    do: Actor.as(principal_id, fn -> Repo.transaction(write) end)

  defp named(name) do
    case name |> String.trim() |> String.normalize(:nfc) do
      "" -> {:error, :unnamed}
      said -> {:ok, said}
    end
  end

  # Each work's one expression, in the order the works were given.
  defp members(work_ids) do
    Enum.reduce_while(work_ids, {:ok, []}, fn work_id, {:ok, held} ->
      case Catalog.expressions_of(work_id) do
        [expression] -> {:cont, {:ok, held ++ [{work_id, expression.id}]}}
        [_ | _] -> {:halt, {:error, {:several_versions, work_id}}}
      end
    end)
  end

  # The set's own expression, which is the one doing the arranging. A set is a work that
  # arranges others, so a set work arranging through two of its expressions, or through
  # none, is not a set this can add to.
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
