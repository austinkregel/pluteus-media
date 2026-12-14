defmodule Pluteus.Catalog.Resolution do
  @moduledoc """
  Chooses the one name a res is shown under.

  The ordering is total: the same res and profile yield the same nomen on every
  call. Ties fall through to the identifier.

  Nothing here writes. Resolution is output only (§7.4).

  Language narrows the candidates before the ordering chooses among them
  ([spec-10] §6.1, [IIIF-PRES] §4.4).

  The profile carries a language *range* and a nomen a language *tag*, matched by
  [RFC4647] §3.3.1 basic filtering (see `matches?/2`). The filter is applied in
  `choose/2`.

  Two res linked as one thing (§7.5) resolve over the names of both. Among them, a
  local name ranks above a shipped one.

  A name deleted on its own is not shown (§14). A name in the recycle bin with the
  res it names is still shown. Across a §7.5 link, while one of the pair is in the
  bin, the other answers for itself.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Repo

  defmodule NoNomenError do
    @moduledoc """
    Raised when a res carries no name resolution is permitted to return.
    """
    defexception [:message]
  end

  @doc """
  The name to show for one res.

  Raises `NoNomenError` when the res carries no visible nomen. §7.4 requires
  resolution to return one.
  """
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

  @doc """
  The name to show for each of many res, as a map keyed by res identifier.

  A res carrying no visible nomen is absent from the result.
  """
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

  @doc """
  The nomens each of many res carries that a profile may see, keyed by res
  identifier. A res carrying none is absent.

  A profile sees the household's shared vocabulary and its own person's variants,
  and no one else's (§7.3).

  Unlike `resolve_many/2`, this does not follow §7.5's links.
  """
  @spec visible_many([Ecto.UUID.t()], Profile.t()) :: %{Ecto.UUID.t() => [Nomen.t()]}
  def visible_many(res_ids, %Profile{} = profile) do
    res_ids
    |> visible(profile)
    |> Repo.all()
    |> Enum.group_by(& &1.res_id)
  end

  @doc """
  Picks one nomen from a set, independently of the order they arrive in.

  The answer does not depend on the order of the set (§7.4). Ties are broken by
  the identifier, so the ordering is total.

  [spec-10] §6.1's language filter narrows the set first, and the ordering chooses
  within what survives.
  """
  @spec choose([Nomen.t()], Profile.t()) :: Nomen.t()
  def choose(nomens, %Profile{} = profile) do
    nomens |> candidates(profile) |> Enum.min_by(&rank/1)
  end

  # [spec-10] §6.1's four clauses, in that order.
  #
  # A profile naming no language narrows nothing: a nil language expresses no
  # preference and does not ask for names that are themselves untagged (Profile).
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

  @doc """
  Whether a nomen's language tag is matched by a profile's language range,
  following [RFC4647] §3.3.1 basic filtering ([spec-10] §6.1).

  A tag matches a range it equals, and a range it extends at a subtag boundary, so
  `en` is matched by `en-GB` and `en-GB` is not matched by `en`. A range is
  satisfied by a tag more specific than itself and never by one less specific.

  Case is ignored ([RFC5646] §2.1).
  """
  @spec matches?(String.t() | nil, String.t() | nil) :: boolean()
  def matches?(nil, _range), do: false
  def matches?(_tag, nil), do: false

  def matches?(tag, range) do
    tag = String.downcase(tag)
    range = String.downcase(range)

    tag == range or String.starts_with?(tag, range <> "-")
  end

  # Clause 3 applies only where every candidate carries a language. Clause 4 takes
  # the untagged names wherever any exist.
  #
  # The language is that of the nomen the ordering would select (§6.1;
  # [IIIF-PRES] leaves this choice to the client).
  defp one_language(tagged) do
    chosen = Enum.min_by(tagged, &rank/1).language

    Enum.filter(tagged, &(&1.language == chosen))
  end

  # One hop only: a same-thing link pairs two res (§7.5).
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

  @doc """
  A query over nomens narrowed to the ones a profile may see (§7.3): the names a source
  gave, the household's, and its own person's variants on them.

  Search reads this same rule.

  A source's names are visible to every profile. A person's variant is visible only
  to that person.

  A profile naming no assigner sees no person's variants. The two clauses are separate
  because SQL equality against NULL is never true.
  """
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

  # The collective agents that are sources (spec-05 §3.1).
  defp sources, do: from(s in "source_agents", select: s.agent_id)

  # Lower sorts first. Each component is read from the row.
  #
  # A nomen with no scheme ranks before one with a scheme (an external identifier,
  # §4.3). A res carrying only identifiers is still shown by one.
  defp rank(nomen) do
    {
      if(is_nil(nomen.scheme), do: 0, else: 1),
      layer(nomen),
      Enum.find_index(Nomen.provenance_rank(), &(&1 == nomen.provenance)),
      nomen.id
    }
  end

  # §7.3 order: a person's own word, then the household's, then a source's name. The
  # assigner's kind says which a name is (a source is a collective agent, spec-05 §3.1).
  defp layer(%Nomen{assigner_id: nil}), do: 1
  defp layer(%Nomen{assigner_kind: :collective_agent}), do: 2
  defp layer(%Nomen{}), do: 0
end
