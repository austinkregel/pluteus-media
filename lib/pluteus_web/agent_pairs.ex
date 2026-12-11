defmodule PluteusWeb.AgentPairs do
  @moduledoc """
  What a pair of agents is said to be, wherever it is shown (spec-03 §8.3's *same agent*):
  on the findings surface, on the page of the agent kept, and in the finder an agent's
  page raises a pair from.

  Each half is named by the name it is shown under, counted by what it is credited on in
  the word the registry counts that kind of thing by, and said to be named by whoever
  named it — the source identifying it, the household, or the files' tags — since that
  is what tells two records of one name apart.

  The one level is said in the words of what the two are: an artist, or the person or
  group one of them is known to be. What deciding it would do is read from
  `Pluteus.Dedup.plan/4`, as every level of a holding is, and a refusal is said in words
  that name the record to keep instead.
  """

  import Ecto.Query, only: [from: 2]
  import PluteusWeb.Words, only: [isolated: 1, listed: 1]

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
  alias PluteusWeb.Words

  # As many as a finder offers before a person narrows what they typed.
  @offered 8

  @doc """
  A pair of agents as its card says it.
  """
  @spec card(Candidate.t(), Profile.t()) :: map()
  def card(%Candidate{} = candidate, %Profile{} = profile) do
    halves = halves([candidate.left_id, candidate.right_id], profile)
    noun = noun(halves)

    %{
      id: candidate.id,
      candidate: candidate,
      kind: :agents,
      glyph: "hero-user",
      halves: halves,
      words: %{levels: %{same_agent: "The same #{noun}"}, noun: noun},
      attempted: attempted(candidate, noun, profile),
      happened: happened(candidate, halves, noun)
    }
  end

  @doc """
  What deciding the pair would do keeping the half named `kept`, as the one level a pair
  of agents is decided at.
  """
  @spec levels(map(), Ecto.UUID.t(), Ecto.UUID.t()) :: [map()]
  def levels(card, kept_id, principal_id) do
    {kept, other} = kept_and_other(card.halves, kept_id)
    label = card.words.levels.same_agent

    case Dedup.plan(card.id, :same_agent, principal_id, kept: kept.id) do
      {:ok, plan} ->
        [%{level: :same_agent, label: label, said: described(plan, kept, other, card.words.noun)}]

      {:error, reason} ->
        [%{level: :same_agent, label: label, refused: refused(reason, kept, other)}]
    end
  end

  @doc """
  The agents a finder on an agent's page offers for what a person typed: the first of the
  other live agents carrying a name containing it, each said as a half of a pair is and by
  what it is credited on and who named it, with the reason it could not be the same where
  one says so whichever were kept (`PluteusWeb.Finder`'s offers).

  Answers the offers and how many agents were found in all, so the finder can say where it
  offers only the first of them.
  """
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

  @doc """
  The half named, and the other one.
  """
  @spec kept_and_other([map()], Ecto.UUID.t()) :: {map(), map()}
  def kept_and_other([%{id: id} = kept, other], id), do: {kept, other}
  def kept_and_other([other, %{id: id} = kept], id), do: {kept, other}

  @doc """
  The pairs deciding an agent is the same as another that it is a half of, with what was
  decided: what its page shows, and changes with "Not right?".
  """
  @spec decided_on(Ecto.UUID.t()) :: [Candidate.t()]
  def decided_on(agent_id) do
    agent_id
    |> Dedup.involving()
    |> Enum.filter(&(&1.decision == :same_agent))
    |> Enum.sort_by(& &1.decided_at, DateTime)
  end

  @doc """
  What an agent's page says of a decision that it and another are one: the other, who
  decided it or, for two joined for carrying one name, that reason, and when.
  """
  @spec decision_said(map(), Ecto.UUID.t(), Profile.t()) :: String.t()
  def decision_said(card, agent_id, profile) do
    [other] = Enum.reject(card.halves, &(&1.id == agent_id))
    on = Calendar.strftime(card.candidate.decided_at, "%-d %B %Y")

    if joined_by_name?(card.candidate) do
      "One #{card.words.noun} with #{isolated(other.name)}, since the two carry the same " <>
        "name, joined on #{on}"
    else
      by = Pairs.proposer(card.candidate.decided_by, profile)
      "One #{card.words.noun} with #{isolated(other.name)}, decided by #{by} on #{on}"
    end
  end

  # The first agents carrying a name holding what was typed, and how many carry one.
  #
  # A name that is what was typed comes first, then one beginning with it, then one with a
  # word beginning with it, then any holding it, each in the order of the names: "Co"
  # offers Coheed and Cambria before ATCO Records, which holds it only inside a word.
  #
  # A record label is an agent placement keys by the label a release names and never
  # credits, and is not offered as the same as an artist; an agent the files both credit
  # and name as a label is.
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

    for id <- ids do
      kind = Map.fetch!(kinds, id)
      nomen = Map.fetch!(names, id)
      source = identified_by(id)
      credited = credited_on(id)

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

  # The source whose identifier the agent carries, where it carries one.
  defp identified_by(agent_id) do
    schemes = Agents.agent_schemes()

    case Repo.one(
           from n in Nomen,
             where: n.res_id == ^agent_id and n.scheme in ^schemes,
             order_by: n.scheme,
             limit: 1,
             select: n.scheme
         ) do
      nil -> nil
      scheme -> Matching.issuer!(scheme)
    end
  end

  defp origin(_nomen, source) when is_binary(source), do: "identified by #{source}"
  defp origin(%Nomen{provenance: :local}, nil), do: "named by the household"
  defp origin(%Nomen{}, nil), do: "named by the files' tags"

  # Whoever named it: a name the household gave is the household's whatever identifies the
  # record (spec-10 §15.3).
  defp named_by(%Nomen{provenance: :local}, _source), do: "As the household names it"
  defp named_by(%Nomen{}, source) when is_binary(source), do: "As #{source} names it"
  defp named_by(%Nomen{}, nil), do: "As the files' tags name it"

  # What the agent is credited on, counted by the word the registry counts that kind of
  # thing by where all of it is one kind, and as holdings otherwise.
  defp credited_on(agent_id) do
    works =
      Repo.all(
        from c in Credit,
          left_join: e in Expression,
          on: e.id == c.expression_id,
          where: c.agent_id == ^agent_id,
          distinct: true,
          select: coalesce(c.work_id, e.work_id)
      )

    categories =
      works
      |> Catalog.categories_of_many()
      |> Enum.flat_map(fn {_work, categories} ->
        for c <- categories, c.scheme == Place.category_scheme(), do: c.value
      end)
      |> Enum.uniq()

    "#{length(works)} #{counted(categories, length(works))}"
  end

  defp counted([category], 1), do: String.downcase(Surfaces.category_icon(category).one)
  defp counted([category], _many), do: Surfaces.category_icon(category).counted
  defp counted(_several_or_none, 1), do: "holding"
  defp counted(_several_or_none, _many), do: "holdings"

  # An artist is not yet known to be a person or a group, so a pair one of whose halves is
  # known to be one is a pair of that.
  defp noun(halves) do
    kinds = Enum.map(halves, & &1.kind)
    narrowed = Enum.find(kinds, &(&1 != :artist))

    (narrowed || :artist) |> Agent.kind_word() |> String.downcase()
  end

  defp nouns("person"), do: "people"
  defp nouns(noun), do: noun <> "s"

  @doc """
  What a finder says it found for what was typed, which is also what the page announces:
  how many, or that nobody else carries a name holding it, and where only the first of
  them are offered, that they are the first. Nothing typed says nothing.
  """
  @spec found_said(String.t(), [map()], non_neg_integer(), atom()) :: String.t()
  def found_said("", _offers, _total, _kind), do: ""

  def found_said(_found, [], 0, kind),
    do: "No other #{kind |> Agent.kind_word() |> String.downcase()} carries a name holding that."

  def found_said(_found, [_one], 1, kind),
    do: "One #{kind |> Agent.kind_word() |> String.downcase()} known by that."

  def found_said(_found, offers, total, kind) when length(offers) == total,
    do:
      "#{Words.capitalized(Words.number(total))} #{kind |> Agent.kind_word() |> String.downcase() |> nouns()} known by that."

  def found_said(_found, offers, total, kind),
    do:
      "The first #{Words.number(length(offers))} of #{Words.number(total)} " <>
        "#{kind |> Agent.kind_word() |> String.downcase() |> nouns()} known by that. " <>
        "Type more to narrow them."

  defp attempted(%Candidate{signal: :member, raised_by: principal}, _noun, profile),
    do: "Proposed by #{Pairs.proposer(principal, profile)}"

  defp attempted(%Candidate{signal: :shared_name}, noun, _profile),
    do: "Two #{nouns(noun)} of one name"

  defp happened(%Candidate{decision: nil}, _halves, noun),
    do: "Two #{nouns(noun)} may be one."

  defp happened(%Candidate{decision: :same_agent} = pair, [left, right], noun) do
    if joined_by_name?(pair),
      do:
        "#{isolated(left.name)} and #{isolated(right.name)} carry the same name, so they are " <>
          "one #{noun}. What that emptied is in the recycle bin.",
      else:
        "#{isolated(left.name)} and #{isolated(right.name)} were decided to be one #{noun}. " <>
          "What that emptied is in the recycle bin."
  end

  defp happened(%Candidate{decision: :distinct}, [left, right], _noun),
    do: "#{isolated(left.name)} and #{isolated(right.name)} were decided not to be the same."

  # spec-05 §10: detection joins two of one name as the System. A person deciding the same
  # pair afterwards is a person's decision, said as one.
  defp joined_by_name?(%Candidate{signal: :shared_name, decision: :same_agent, decided_by: by}),
    do: Repo.get!(Principal, by).role == "system"

  defp joined_by_name?(%Candidate{}), do: false

  defp described(plan, kept, other, noun) do
    moved = plan["moved"]
    credits = length(moved["credits"])

    rest =
      Enum.sum(
        for key <-
              ~w(associations associations_dropped annotations_on annotations_for derivations stars stars_dropped ratings ratings_dropped),
            do: length(moved[key])
      )

    names = other.id |> other_names(kept.id) |> Enum.map(&isolated/1)
    name = isolated(other.name)

    [
      credits > 0 &&
        "Every credit naming #{name} moves to the one #{noun}: #{credits} in all.",
      rest > 0 &&
        "Everything else that names #{name} moves with them, anyone's stars among it.",
      names != [] &&
        "The name #{listed(names)} stays, as one the #{noun} is also known as, so a search " <>
          "for it still finds them.",
      "Files credited either way go on arriving under the one #{noun}.",
      "#{name} goes to the recycle bin."
    ]
    |> Enum.filter(&is_binary/1)
  end

  # The names the other record carries that the kept one does not, which the decision
  # copies across.
  defp other_names(other, kept) do
    gone = from(r in RecycledRes, select: r.res_id)

    held =
      from n in Nomen, where: n.res_id == ^kept and is_nil(n.scheme), select: n.nomen_string

    Repo.all(
      from n in Nomen,
        where: n.res_id == ^other and is_nil(n.scheme) and n.id not in subquery(gone),
        where: n.nomen_string not in subquery(held),
        order_by: n.nomen_string,
        distinct: true,
        select: n.nomen_string
    )
  end

  # A pair already decided not to be the same is not raised again, so it is offered as
  # refused rather than refused once chosen.
  defp refused_either_way(agent_id, half) do
    [left, right] = Enum.sort([agent_id, half.id])

    cond do
      Repo.exists?(
        from c in Candidate,
          where: c.left_id == ^left and c.right_id == ^right and c.decision == :distinct
      ) ->
        "These two were decided not to be the same"

      reason = Agents.refused_either_way(agent_id, half.id) ->
        refused(reason, nil, half)

      true ->
        nil
    end
  end

  # Each reason a decision about two agents gives, in words that say which record to keep
  # instead where keeping the other would do. A reason with no clause raises.
  defp refused({:identified_as_two, scheme}, _kept, _other) do
    source = Matching.issuer!(scheme)
    "Both carry a #{source} identifier, and #{source} names them as two"
  end

  defp refused(:kinds_differ, _kept, _other),
    do: "One is known to be a person and the other a group, which no decision makes one"

  defp refused(:kept_is_less_specific, kept, other) do
    kind = Agent.kind_word(other.kind) |> String.downcase()
    other = isolated(other.name)

    "#{isolated(kept.name)} is known only as an artist and #{other} as a #{kind}, and a " <>
      "record is narrowed but never widened, so keep #{other}'s record and the name it has"
  end

  defp refused(:other_is_a_principal, _kept, other),
    do:
      "#{isolated(other.name)} is the person a principal acts as, so keep its record and " <>
        "the name it has"

  defp refused(:other_is_a_source, _kept, other),
    do:
      "#{isolated(other.name)} is a source matching reads, so keep its record and the name " <>
        "it has"

  defp refused(:other_is_the_household, _kept, other),
    do:
      "#{isolated(other.name)} is the household itself, so keep its record and the name " <>
        "it has"
end
