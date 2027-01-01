defmodule PluteusWeb.AgentPairs do
  @moduledoc "What a pair of agents is said to be, wherever it is shown."

  import Ecto.Query, only: [from: 2]
  import PluteusWeb.Words, only: [isolated: 1]

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Agents
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.IssuerKey
  alias Pluteus.Ingest.Place
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Matching.Registry, as: Matching
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Native
  alias PluteusWeb.Pairs
  alias PluteusWeb.Surfaces.Agent

  @offered 8

  @keeps_other ~w(kept_is_less_specific other_is_a_principal other_is_a_source other_is_the_household)a

  @doc "Each pair of agents as its card says it, in order."
  @spec cards([Candidate.t()], Profile.t()) :: [map()]
  def cards([], _profile), do: []

  def cards(candidates, %Profile{} = profile) do
    agents = candidates |> Enum.flat_map(&[&1.left_id, &1.right_id]) |> Enum.uniq()
    halves = agents |> halves(profile) |> Map.new(&{&1.id, &1})
    joined = joined_by_name(candidates)

    proposers =
      for(%{signal: :member} = c <- candidates, do: c.raised_by) |> Pairs.proposers(profile)

    for candidate <- candidates do
      halves = [Map.fetch!(halves, candidate.left_id), Map.fetch!(halves, candidate.right_id)]

      candidate
      |> card(halves, MapSet.member?(joined, candidate.id), proposers)
      |> Map.put(:profile, profile)
    end
  end

  defp card(candidate, halves, joined_by_name, proposers) do
    noun = noun(halves)

    %{
      id: candidate.id,
      candidate: candidate,
      kind: :agents,
      glyph: "hero-user",
      halves: halves,
      joined_by_name: joined_by_name,
      words: %{levels: %{same_agent: "The same #{noun}"}, noun: noun},
      attempted: attempted(candidate, noun, proposers),
      happened: happened(candidate, halves, noun, joined_by_name)
    }
  end

  @doc "What deciding the pair would do keeping the half named kept."
  @spec levels(map(), Ecto.UUID.t(), Ecto.UUID.t()) :: [map()]
  def levels(card, kept_id, principal_id) do
    {kept, other} = kept_and_other(card.halves, kept_id)
    label = card.words.levels.same_agent

    case Dedup.plan(card.id, :same_agent, principal_id, kept: kept.id) do
      {:ok, _plan} ->
        [%{level: :same_agent, label: label, said: described(kept, other)}]

      {:error, reason} ->
        [%{level: :same_agent, label: label, refused: refused(reason, kept, other)}]
    end
  end

  @doc "The agents offered for what was typed on an agent's page, and how many were found."
  @spec offers(Ecto.UUID.t(), String.t(), Profile.t()) :: {[map()], non_neg_integer()}
  def offers(agent_id, typed, %Profile{} = profile) do
    case String.trim(typed) do
      "" ->
        {[], 0}

      typed ->
        {ids, total} = named_like(typed, agent_id)

        offered =
          for half <- halves(ids, profile) do
            Map.merge(half, %{
              refused: refused_either_way(agent_id, half),
              said: "Credited on #{half.credited} · #{half.origin}"
            })
          end

        {offered, total}
    end
  end

  @doc "The half named, and the other one."
  @spec kept_and_other([map()], Ecto.UUID.t()) :: {map(), map()}
  def kept_and_other([%{id: id} = kept, other], id), do: {kept, other}
  def kept_and_other([other, %{id: id} = kept], id), do: {kept, other}

  @doc "The same-agent decisions an agent is a half of."
  @spec decided_on(Ecto.UUID.t()) :: [Candidate.t()]
  def decided_on(agent_id) do
    agent_id
    |> Dedup.involving()
    |> Enum.filter(&(&1.decision == :same_agent))
    |> Enum.sort_by(& &1.decided_at, DateTime)
  end

  @doc "What an agent's page says of a decision that it and another are one."
  @spec decision_said(map(), Ecto.UUID.t(), Profile.t()) :: String.t()
  def decision_said(card, agent_id, profile) do
    [other] = Enum.reject(card.halves, &(&1.id == agent_id))
    on = Calendar.strftime(card.candidate.decided_at, "%-d %B %Y")
    joined = "Joined with #{isolated(other.name)} · #{on}"

    cond do
      card.joined_by_name -> "#{joined} · same name"
      by = Pairs.proposer(card.candidate.decided_by, profile) -> "#{joined} · by #{by}"
      true -> "#{joined} · No person"
    end
  end

  defp named_like(typed, except) do
    escaped = String.replace(typed, ~w(\\ % _), &("\\" <> &1))
    anywhere = "%" <> escaped <> "%"
    beginning = escaped <> "%"
    word = "% " <> escaped <> "%"
    gone = from(r in RecycledRes, select: r.res_id)
    purged = from(t in Tombstone, select: t.res_id)
    labels = from(k in IssuerKey, select: k.issuer_id)
    credited = from(c in Credit, select: c.agent_id)
    agents = Agents.kinds()

    matching =
      from n in Nomen,
        join: r in Res,
        on: r.id == n.res_id,
        where: is_nil(n.scheme) and ilike(n.nomen_string, ^anywhere),
        where: r.kind in ^agents and r.id != ^except,
        where: r.id not in subquery(gone) and r.id not in subquery(purged),
        where: r.id not in subquery(labels) or r.id in subquery(credited)

    offered =
      Repo.all(
        from [n, r] in matching,
          group_by: r.id,
          order_by: [
            fragment(
              "min(CASE WHEN lower(?) = lower(?) THEN 0 WHEN ? ILIKE ? THEN 1 WHEN ? ILIKE ? THEN 2 ELSE 3 END)",
              n.nomen_string,
              ^typed,
              n.nomen_string,
              ^beginning,
              n.nomen_string,
              ^word
            ),
            fragment("min(lower(?))", n.nomen_string),
            r.id
          ],
          limit: @offered,
          select: r.id
      )

    total = Repo.one(from [_n, r] in matching, select: count(r.id, :distinct))

    {offered, total}
  end

  defp halves(ids, profile) do
    names = Resolution.resolve_many(ids, profile)
    kinds = Map.new(Repo.all(from r in Res, where: r.id in ^ids, select: {r.id, r.kind}))
    sources = identified_by(ids)
    credits = credited_on(ids)

    for id <- ids do
      kind = Map.fetch!(kinds, id)
      nomen = Map.fetch!(names, id)
      source = sources[id]
      credited = Map.fetch!(credits, id)

      %{
        id: id,
        kind: kind,
        name: nomen.nomen_string,
        credited: credited,
        label: "#{isolated(nomen.nomen_string)}, credited on #{credited}",
        at: "/#{Map.fetch!(Native.paths(), kind)}/#{id}",
        source: source,
        named_by: named_by(nomen, source),
        origin: origin(nomen, source)
      }
    end
  end

  defp identified_by(agent_ids) do
    schemes = Agents.agent_schemes()

    Repo.all(
      from n in Nomen,
        where: n.res_id in ^agent_ids and n.scheme in ^schemes,
        distinct: n.res_id,
        order_by: [n.res_id, n.scheme],
        select: {n.res_id, n.scheme}
    )
    |> Map.new(fn {agent, scheme} -> {agent, Matching.issuer!(scheme)} end)
  end

  defp origin(_nomen, source) when is_binary(source), do: "identified by #{source}"
  defp origin(%Nomen{provenance: :local}, nil), do: "named by the household"
  defp origin(%Nomen{}, nil), do: "named by the files' tags"

  defp named_by(%Nomen{provenance: :local}, _source), do: "From the household"
  defp named_by(%Nomen{}, source) when is_binary(source), do: "From #{source}"
  defp named_by(%Nomen{}, nil), do: "From the files' tags"

  defp credited_on(agent_ids) do
    works =
      Repo.all(
        from c in Credit,
          left_join: e in Expression,
          on: e.id == c.expression_id,
          where: c.agent_id in ^agent_ids,
          distinct: true,
          select: {c.agent_id, coalesce(c.work_id, e.work_id)}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    categories = works |> Map.values() |> List.flatten() |> Enum.uniq() |> categorized()

    Map.new(agent_ids, fn agent ->
      credited = Map.get(works, agent, [])
      kinds = credited |> Enum.flat_map(&Map.get(categories, &1, [])) |> Enum.uniq()

      {agent, "#{length(credited)} #{counted(kinds, length(credited))}"}
    end)
  end

  defp categorized(work_ids) do
    Map.new(Catalog.categories_of_many(work_ids), fn {work, categories} ->
      {work, for(c <- categories, c.scheme == Place.category_scheme(), do: c.value)}
    end)
  end

  defp counted([category], 1), do: String.downcase(Surfaces.category_icon(category).one)
  defp counted([category], _many), do: Surfaces.category_icon(category).counted
  defp counted(_several_or_none, 1), do: "holding"
  defp counted(_several_or_none, _many), do: "holdings"

  defp noun(halves) do
    kinds = Enum.map(halves, & &1.kind)
    narrowed = Enum.find(kinds, &(&1 != :artist))

    (narrowed || :artist) |> Agent.kind_word() |> String.downcase()
  end

  @doc "The word for several of a kind of agent, from the word for one."
  @spec nouns(String.t()) :: String.t()
  def nouns("person"), do: "people"
  def nouns(noun), do: noun <> "s"

  @doc "What a finder says it found for what was typed, which is also what the page announces."
  @spec found_said(String.t(), [map()], non_neg_integer(), atom()) :: String.t()
  def found_said("", _offers, _total, _kind), do: ""

  def found_said(found, [], 0, kind),
    do: "No other #{kind |> Agent.kind_word() |> String.downcase()} named “#{isolated(found)}”"

  def found_said(_found, [_one], 1, kind),
    do: "1 #{kind |> Agent.kind_word() |> String.downcase()}"

  def found_said(_found, offers, total, kind) when length(offers) == total,
    do: "#{total} #{kind |> Agent.kind_word() |> String.downcase() |> nouns()}"

  def found_said(_found, offers, total, kind),
    do:
      "#{length(offers)} of #{total} #{kind |> Agent.kind_word() |> String.downcase() |> nouns()}"

  defp attempted(%Candidate{signal: :member, raised_by: principal}, _noun, proposers),
    do: Pairs.proposed(Map.fetch!(proposers, principal))

  defp attempted(%Candidate{signal: :shared_name}, _noun, _proposers), do: "Name comparison"

  defp happened(%Candidate{decision: nil}, _halves, _noun, _joined_by_name), do: "May be the same"

  defp happened(%Candidate{decision: :same_agent}, _halves, noun, true),
    do: "Same name · one #{noun} now"

  defp happened(%Candidate{decision: :same_agent}, _halves, noun, false), do: "One #{noun} now"

  defp happened(%Candidate{decision: :distinct}, _halves, _noun, _joined_by_name),
    do: "Decided not the same"

  defp joined_by_name(candidates) do
    joined = for %{signal: :shared_name, decision: :same_agent} = c <- candidates, do: c
    deciders = joined |> Enum.map(& &1.decided_by) |> Enum.uniq()

    system =
      MapSet.new(
        Repo.all(
          from p in Principal, where: p.id in ^deciders and p.role == "system", select: p.id
        )
      )

    for c <- joined, MapSet.member?(system, c.decided_by), into: MapSet.new(), do: c.id
  end

  defp described(kept, other) do
    name = isolated(other.name)

    [
      "Everything naming #{name} moves to #{isolated(kept.name)}, and #{name} goes to " <>
        "the recycle bin."
    ]
  end

  defp refused_either_way(agent_id, half) do
    [left, right] = Enum.sort([agent_id, half.id])

    cond do
      Repo.exists?(
        from c in Candidate,
          where: c.left_id == ^left and c.right_id == ^right and c.decision == :distinct
      ) ->
        "Already decided not the same"

      reason = Agents.refused_either_way(agent_id, half.id) ->
        refused(reason, nil, half)

      true ->
        nil
    end
  end

  defp refused({:identified_as_two, scheme}, _kept, _other),
    do: "#{Matching.issuer!(scheme)} names them as two"

  defp refused(:kinds_differ, _kept, _other), do: "One is a person and the other a group"

  defp refused(reason, _kept, other) when reason in @keeps_other,
    do: "Needs #{isolated(other.name)}'s record and name kept"
end
