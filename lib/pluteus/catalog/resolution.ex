defmodule Pluteus.Catalog.Resolution do
  @moduledoc "Chooses the one name a res is shown under, for a profile."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Repo

  defmodule NoNomenError do
    @moduledoc "Raised when a res carries no name resolution may return."
    defexception [:message]
  end

  @doc "The name to show for one res, raising when it carries no visible name."
  @spec resolve(Ecto.UUID.t(), Profile.t()) :: Nomen.t()
  def resolve(res_id, %Profile{} = profile) do
    case resolve_many([res_id], profile) do
      %{^res_id => nomen} ->
        nomen

      _no_match ->
        raise NoNomenError,
          message: "res #{res_id} carries no nomen visible to this profile"
    end
  end

  @doc "The name to show for each of many res, keyed by res identifier."
  @spec resolve_many([Ecto.UUID.t()], Profile.t()) :: %{Ecto.UUID.t() => Nomen.t()}
  def resolve_many(res_ids, %Profile{} = profile) do
    groups = same_thing_groups(res_ids)

    by_res =
      groups
      |> Map.values()
      |> List.flatten()
      |> Enum.uniq()
      |> visible(profile)
      |> Repo.all()
      |> Enum.group_by(& &1.res_id)

    for {res_id, group} <- groups,
        nomens = Enum.flat_map(group, &Map.get(by_res, &1, [])),
        nomens != [],
        into: %{} do
      {res_id, choose(nomens, profile)}
    end
  end

  @doc "The nomens each of many res carries that a profile may see, keyed by res identifier."
  @spec visible_many([Ecto.UUID.t()], Profile.t()) :: %{Ecto.UUID.t() => [Nomen.t()]}
  def visible_many(res_ids, %Profile{} = profile) do
    res_ids
    |> visible(profile)
    |> Repo.all()
    |> Enum.group_by(& &1.res_id)
  end

  @doc "Picks one nomen from a set, independently of the order they arrive in."
  @spec choose([Nomen.t()], Profile.t()) :: Nomen.t()
  def choose(nomens, %Profile{} = profile) do
    nomens |> candidates(profile) |> Enum.min_by(&rank/1)
  end

  defp candidates(nomens, %Profile{language: nil}), do: nomens

  defp candidates(nomens, %Profile{language: range}) do
    {tagged, untagged} = Enum.split_with(nomens, & &1.language)
    matching = Enum.filter(tagged, &matches?(&1.language, range))

    cond do
      tagged == [] -> nomens
      matching != [] -> matching
      untagged == [] -> one_language(tagged)
      true -> untagged
    end
  end

  @doc "Whether a nomen's language tag is matched by a profile's language range."
  @spec matches?(String.t() | nil, String.t() | nil) :: boolean()
  def matches?(nil, _range), do: false
  def matches?(_tag, nil), do: false

  def matches?(tag, range) do
    tag = String.downcase(tag)
    range = String.downcase(range)

    tag == range or String.starts_with?(tag, range <> "-")
  end

  defp one_language(tagged) do
    chosen = Enum.min_by(tagged, &rank/1).language

    Enum.filter(tagged, &(&1.language == chosen))
  end

  defp same_thing_groups(res_ids) do
    links =
      Repo.all(
        from a in Association,
          where: a.refinement == ^Association.same_thing(),
          where: a.subject_id in ^res_ids or a.object_id in ^res_ids,
          select: {a.subject_id, a.object_id}
      )

    involved = Enum.uniq(res_ids ++ Enum.flat_map(links, &Tuple.to_list/1))
    bin = recyclings_holding(involved)

    Map.new(res_ids, fn res_id ->
      linked =
        for {subject_id, object_id} <- links,
            res_id in [subject_id, object_id],
            other <- [subject_id, object_id],
            other != res_id,
            Map.get(bin, other) in [nil, Map.get(bin, res_id)],
            do: other

      {res_id, [res_id | linked]}
    end)
  end

  defp recyclings_holding(res_ids) do
    Map.new(
      Repo.all(
        from r in RecycledRes,
          where: r.res_id in ^res_ids,
          select: {r.res_id, r.recycling_id}
      )
    )
  end

  defp visible(res_ids, profile) do
    from(n in Nomen,
      left_join: own in RecycledRes,
      on: own.res_id == n.id,
      left_join: holder in RecycledRes,
      on: holder.res_id == n.res_id,
      where: n.res_id in ^res_ids,
      where: is_nil(own.res_id) or own.recycling_id == holder.recycling_id
    )
    |> assigned_for(profile)
  end

  @doc "A query over the nomens a profile may see: a source's names, the household's, and its own."
  @spec assigned_for(Ecto.Queryable.t(), Profile.t()) :: Ecto.Query.t()
  def assigned_for(query, %Profile{assigner_id: nil}) do
    from n in query, where: is_nil(n.assigner_id) or n.assigner_id in subquery(sources())
  end

  def assigned_for(query, %Profile{assigner_id: assigner_id}) do
    from n in query,
      where:
        is_nil(n.assigner_id) or n.assigner_id == ^assigner_id or
          n.assigner_id in subquery(sources())
  end

  defp sources, do: from(s in "source_agents", select: s.agent_id)

  defp rank(nomen) do
    {
      if(is_nil(nomen.scheme), do: 0, else: 1),
      layer(nomen),
      Enum.find_index(Nomen.provenance_rank(), &(&1 == nomen.provenance)),
      nomen.id
    }
  end

  defp layer(%Nomen{assigner_id: nil}), do: 1
  defp layer(%Nomen{assigner_kind: :collective_agent}), do: 2
  defp layer(%Nomen{}), do: 0
end
