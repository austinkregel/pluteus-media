defmodule PluteusWeb.Pairs do
  @moduledoc """
  What a pair of holdings is said to be on the findings surface ([spec-10] §16.1), and
  what deciding it at each level would do (spec-03 §8.3).

  Each half is named the way a person finds it: a track on a release by the release and
  its place there, and anything else by its own name. Each links to where §12.1 presents
  it, by the one rule every row follows (`PluteusWeb.Members.path/1`).

  The levels are said in the words of what the two are (`Pluteus.Surfaces.Registry.sameness/1`),
  and what each would do is read from `Pluteus.Dedup.plan/4`, which carries the decision
  out and rolls it back: a level is described by what deciding it does rather than by
  what it ought to do, and a level the pair does not admit is refused with the reason
  deciding would give.
  """

  import Ecto.Query, only: [from: 2]
  import PluteusWeb.Words, only: [isolated: 1, listed: 1]

  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Agents
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Lifecycle
  alias Pluteus.Matching.Registry, as: Matching
  alias Pluteus.Music
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias Pluteus.Representation.ComposedName
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.AgentPairs
  alias PluteusWeb.Members

  @levels ~w(same_work same_expression same_manifestation same_holding)a

  # What a level makes the two, as the noun its decision says they are one of.
  @level_nouns %{
    same_work: :work,
    same_expression: :expression,
    same_manifestation: :manifestation,
    same_holding: :digital_item
  }

  # What the bin is said to hold, nearest the bytes first, which is the order a person
  # reads "its own track, recording and song" in: each kind of thing a person holds.
  @going_order [:digital_item, :item, :manifestation, :expression, :work]

  # What goes into the bin with those because it is part of them (`Pluteus.Lifecycle`'s
  # closure): a res's names, a file's stored bytes, the addresses into it and what tools
  # derived from it. Each is listed rather than left to fall through, so a kind recycling
  # comes to take that is neither raises instead of going unsaid.
  @carried_along [:nomen, :asset, :address, :annotation]

  @typedoc """
  One half of a pair, as its card says it. `work_id` is the work it is under now, which is
  where it is linked; `own_work_id` is the work it is of in its own right, which is the one
  that survives a decision keeping it. `label` is the half as a sentence carries it, its
  names isolated (`PluteusWeb.Words.isolated/1`); `name` is the bare name a control is
  labelled with.
  """
  @type half :: %{
          id: Ecto.UUID.t(),
          work_id: Ecto.UUID.t() | nil,
          own_work_id: Ecto.UUID.t() | nil,
          name: String.t(),
          label: String.t(),
          at: String.t(),
          category: String.t() | nil
        }

  @doc """
  The levels a decision may name, in the order the card offers them: the widest first,
  because the first thing a person is asked is what the two are.
  """
  @spec levels() :: [Dedup.level()]
  def levels, do: @levels

  @doc """
  A pair as its card says it: its halves, the words it is asked about in, who or what
  raised it, and what has happened to it.
  """
  @spec card(Candidate.t(), Profile.t()) :: map()
  def card(%Candidate{} = candidate, %Profile{} = profile) do
    [card] = cards([candidate], profile)
    card
  end

  @doc """
  Every pair's card, as `card/2` says each, in order. What the halves are, belong to and
  are called, where each is held and who proposed the pair are each read for all of them
  at once, so the number of queries does not grow with the number of pairs.
  """
  @spec cards([Candidate.t()], Profile.t()) :: [map()]
  def cards(candidates, %Profile{} = profile) do
    agents = MapSet.new(Agents.agents_among(Enum.map(candidates, & &1.left_id)))

    {of_agents, of_holdings} =
      Enum.split_with(candidates, &MapSet.member?(agents, &1.left_id))

    cards =
      Map.new(
        AgentPairs.cards(of_agents, profile) ++ holdings_cards(of_holdings, profile),
        &{&1.id, &1}
      )

    Enum.map(candidates, &Map.fetch!(cards, &1.id))
  end

  defp holdings_cards([], _profile), do: []

  defp holdings_cards(candidates, profile) do
    found = found(candidates, profile)
    Enum.map(candidates, &holdings_card(&1, found))
  end

  defp holdings_card(candidate, found) do
    halves = for id <- [candidate.left_id, candidate.right_id], do: half(candidate, id, found)
    words = Surfaces.sameness(shared_category(halves))

    %{
      id: candidate.id,
      candidate: candidate,
      kind: :holdings,
      glyph: "hero-square-2-stack",
      halves: halves,
      words: words,
      attempted: attempted(candidate, found.proposers),
      happened: happened(candidate, halves, words)
    }
  end

  @doc """
  The levels a card's pair may be decided at: a holding's four, or an agent's one.
  """
  @spec levels_of(map()) :: [Dedup.level()]
  def levels_of(%{kind: :agents}), do: [:same_agent]
  def levels_of(%{kind: :holdings}), do: @levels

  @doc """
  What deciding the pair at each level would do, keeping the half named `kept`: each
  level's label, and either the sentences that describe it or the reason it is refused.
  """
  @spec levels(map(), Ecto.UUID.t(), Ecto.UUID.t()) :: [map()]
  def levels(%{kind: :agents} = card, kept_id, principal_id),
    do: AgentPairs.levels(card, kept_id, principal_id)

  def levels(card, kept_id, principal_id) do
    {kept, other} = kept_and_other(card.halves, kept_id)

    for level <- @levels do
      label = Map.fetch!(card.words.levels, level)

      case Dedup.plan(card.id, level, principal_id, kept: kept.id) do
        {:ok, plan} ->
          %{level: level, label: label, said: described(level, plan, kept, other, card.words)}

        {:error, reason} ->
          %{level: level, label: label, refused: refused(reason, kept, other, card.words)}
      end
    end
  end

  @doc """
  The noun a level makes the two one of: "song" for the same song.
  """
  @spec noun(map(), Dedup.level()) :: String.t()
  def noun(%{kind: :agents} = card, :same_agent), do: card.words.noun
  def noun(card, level), do: Map.fetch!(card.words.nouns, Map.fetch!(@level_nouns, level))

  @doc """
  The half named, and the other one.
  """
  @spec kept_and_other([map()], Ecto.UUID.t()) :: {map(), map()}
  def kept_and_other([%{id: id} = kept, other], id), do: {kept, other}
  def kept_and_other([other, %{id: id} = kept], id), do: {kept, other}

  @doc """
  How long the recycle bin holds what a decision empties, in days.
  """
  @spec window_days() :: pos_integer()
  def window_days, do: Lifecycle.window_days()

  # What the cards of these pairs are drawn from, each read once for all of their halves:
  # the manifestation and the work each half is under, the work it is of in its own right,
  # what that is called, what each is, where each track is held, and who proposed a pair a
  # member raised.
  defp found(candidates, profile) do
    ids = candidates |> Enum.flat_map(&[&1.left_id, &1.right_id]) |> Enum.uniq()
    manifestations = manifestations_of(ids)
    works = Catalog.works_of_many(ids)
    own_works = own_works(candidates, manifestations, works)

    named =
      for {{_pair, id}, own} <- own_works, uniq: true, do: own || Map.fetch!(manifestations, id)

    %{
      manifestations: manifestations,
      works: works,
      own_works: own_works,
      names: names(named, profile),
      categories: works |> Map.values() |> Enum.uniq() |> Entries.categories_of(),
      places: manifestations |> Map.values() |> Enum.uniq() |> Music.places(profile),
      proposers: proposers(for(%{signal: :member} = c <- candidates, do: c.raised_by), profile)
    }
  end

  # The work each half is of in its own right, by its pair and its identifier, since a pair
  # decided and one not may share a half. A decision at a level of sameness moves one half
  # under the other's work, so read now both would be one work and one name; the decision
  # records the work each moved thing left, and that is the half's own.
  defp own_works(candidates, manifestations, works) do
    expressions =
      for(
        %Candidate{decision: :same_work} = c <- candidates,
        id <- [c.left_id, c.right_id],
        uniq: true,
        do: Map.fetch!(manifestations, id)
      )
      |> expressions_in()

    for candidate <- candidates, id <- [candidate.left_id, candidate.right_id], into: %{} do
      manifestation = Map.fetch!(manifestations, id)
      embodied = Map.get(expressions, manifestation, [])

      {{candidate.id, id}, own_work(candidate, manifestation, embodied, works[id])}
    end
  end

  defp own_work(%Candidate{decision: :same_work, moved: moved}, _manifestation, embodied, work),
    do: Enum.find_value(embodied, work, &moved["expressions"][&1])

  defp own_work(%Candidate{decision: :same_expression, moved: moved}, manifestation, _, work),
    do: if(manifestation == moved["manifestation"], do: moved["from_work"], else: work)

  defp own_work(%Candidate{}, _manifestation, _embodied, work), do: work

  # The expressions each manifestation embodies, by identifier.
  defp expressions_in([]), do: %{}

  defp expressions_in(manifestation_ids) do
    Repo.all(
      from e in Embodiment,
        where: e.manifestation_id in ^manifestation_ids,
        order_by: e.expression_id,
        select: {e.manifestation_id, e.expression_id}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  # The pair is stored in identifier order, so the left half is the one minted first,
  # which is the one matching keeps and the one offered first.
  #
  # A half is named by its own work, which is the name that survives a decision, and
  # linked where it is now. A half that is a version of nothing yet is named by its own
  # edition.
  #
  # A half that is a track of a live release is said by the release and its position on
  # it, and linked to the release; any other by its own name, linked where it is.
  defp half(candidate, id, found) do
    manifestation = Map.fetch!(found.manifestations, id)
    work_id = found.works[id]
    own_work_id = Map.fetch!(found.own_works, {candidate.id, id})
    name = Map.fetch!(found.names, own_work_id || manifestation)
    category = work_id && found.categories[work_id]

    {label, at} =
      case work_id && found.places[manifestation] do
        %{track: track, album: album} ->
          {"#{isolated(album.name)}, track #{track}",
           Members.path(%{work_id: album.work_id, category: "album"})}

        _not_a_track ->
          {isolated(name), at(manifestation, work_id, category)}
      end

    %{
      id: id,
      work_id: work_id,
      own_work_id: own_work_id,
      name: name,
      label: label,
      at: at,
      category: category
    }
  end

  defp at(_manifestation, work_id, category) when is_binary(work_id),
    do: Members.path(%{work_id: work_id, category: category})

  defp at(manifestation, nil, _category), do: Members.path(%{manifestation_id: manifestation})

  # The manifestation each half is, or is a file of. A half that is neither raises: a pair
  # of holdings names nothing else.
  defp manifestations_of(ids) do
    kinds = Map.new(Repo.all(from r in Res, where: r.id in ^ids, select: {r.id, r.kind}))

    carried =
      Map.new(
        Repo.all(from d in DigitalItem, where: d.id in ^ids, select: {d.id, d.manifestation_id})
      )

    Map.new(ids, fn id ->
      case Map.fetch!(kinds, id) do
        :manifestation -> {id, id}
        :digital_item -> {id, Map.fetch!(carried, id)}
      end
    end)
  end

  # A res with no name a person can see is named by §6.3's composition, as every other
  # surface names it.
  defp names(ids, profile) do
    resolved = Resolution.resolve_many(ids, profile)
    unnamed = Repo.all(from r in Res, where: r.id in ^(ids -- Map.keys(resolved)))
    composed = ComposedName.for_many(unnamed, profile)

    Map.new(ids, fn id ->
      {id, if(resolved[id], do: resolved[id].nomen_string, else: Map.fetch!(composed, id))}
    end)
  end

  # The words follow what both halves are. Halves of two categories, or of none, are
  # said in the words that claim no category.
  defp shared_category([%{category: category}, %{category: category}])
       when is_binary(category),
       do: category

  defp shared_category(_halves), do: nil

  defp attempted(%Candidate{signal: :member, raised_by: principal}, proposers),
    do: "Proposed by #{Map.fetch!(proposers, principal)}"

  defp attempted(%Candidate{signal: :digest}, _proposers), do: "Comparing the bytes of every file"

  defp attempted(%Candidate{signal: :external_identifier}, _proposers),
    do: "Comparing the identifiers holdings carry"

  defp attempted(%Candidate{signal: :perceptual}, _proposers),
    do: "Comparing what pictures look like"

  defp attempted(%Candidate{signal: :matching, source: source}, _proposers),
    do: "Matching against the #{Matching.name!(source)} copy"

  @doc """
  The person behind a principal who proposed or decided a pair, as `proposers/2` says each.
  """
  @spec proposer(Ecto.UUID.t(), Profile.t()) :: String.t()
  def proposer(principal_id, profile),
    do: [principal_id] |> proposers(profile) |> Map.fetch!(principal_id)

  @doc """
  The people behind the principals who proposed pairs, keyed by principal: each by the name
  the profile shows them by, isolated for the sentence it is said in, or what a principal
  with no person of its own is said to be. In a fixed number of queries however many there
  are.
  """
  @spec proposers([Ecto.UUID.t()], Profile.t()) :: %{Ecto.UUID.t() => String.t()}
  def proposers([], _profile), do: %{}

  def proposers(principal_ids, profile) do
    people =
      Map.new(
        Repo.all(from p in Principal, where: p.id in ^principal_ids, select: {p.id, p.person_id})
      )

    names =
      people |> Map.values() |> Enum.reject(&is_nil/1) |> Resolution.resolve_many(profile)

    Map.new(principal_ids, fn principal ->
      case Map.fetch!(people, principal) do
        nil -> {principal, "a principal with no person of its own"}
        person -> {principal, isolated(Map.fetch!(names, person).nomen_string)}
      end
    end)
  end

  defp happened(%Candidate{decision: nil, signal: :digest}, [left, right], _words),
    do: "#{left.label} and #{right.label} hold the same bytes."

  defp happened(%Candidate{decision: nil, signal: :external_identifier}, [left, right], _words),
    do: "#{left.label} and #{right.label} carry one identifier."

  defp happened(%Candidate{decision: nil}, [left, right], _words),
    do: "#{left.label} and #{right.label} may be the same."

  defp happened(%Candidate{decision: level, signal: :matching}, [left, right], words)
       when level in @levels do
    noun = Map.fetch!(words.nouns, Map.fetch!(@level_nouns, level))

    "#{left.label} and #{right.label} carry one #{noun}'s identifier, so they are now one " <>
      "#{noun}. What that emptied is in the recycle bin."
  end

  # A pair a person decided, opened where the decision is shown so it can be changed.
  defp happened(%Candidate{decision: level}, [left, right], words) when level in @levels do
    noun = Map.fetch!(words.nouns, Map.fetch!(@level_nouns, level))

    "#{left.label} and #{right.label} were decided to be one #{noun}. What that emptied is " <>
      "in the recycle bin."
  end

  defp happened(%Candidate{decision: :distinct, signal: :matching}, [left, right], _words),
    do:
      "Matching joined #{left.label} and #{right.label}, and someone has since decided " <>
        "they are not the same."

  defp described(level, plan, kept, other, words) do
    said = Surfaces.sameness_said()

    [
      lead(Map.fetch!(said, Atom.to_string(level)), kept, other, words),
      going(plan["going"], other, words, said),
      carried(plan["moved"]["carried"], other, said)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp lead(sentence, kept, other, words) do
    fill(sentence, %{
      "kept" => kept.label,
      "other" => other.label,
      "work" => words.nouns.work,
      "expression" => words.nouns.expression,
      "expressions" => words.expressions,
      "manifestation" => words.nouns.manifestation
    })
  end

  defp going([], _other, _words, _said), do: nil

  defp going(going, other, words, said) do
    kinds = going |> Enum.map(& &1["kind"]) |> Enum.uniq()

    case kinds -- (@going_order ++ @carried_along) do
      [] ->
        :ok

      unnamed ->
        raise ArgumentError, "a decision would recycle #{inspect(unnamed)}, which no noun names"
    end

    nouns = for kind <- @going_order, kind in kinds, do: Map.fetch!(words.nouns, kind)
    said_going(nouns, other, said)
  end

  defp said_going([], _other, _said), do: nil

  defp said_going(nouns, other, said) do
    sentence = if match?([_one], nouns), do: said["going_one"], else: said["going_many"]

    fill(sentence, %{"other" => other.label, "going" => listed(nouns)})
  end

  defp carried(nil, _other, _said), do: nil
  defp carried([], _other, _said), do: nil

  defp carried(credits, other, said) do
    names = credits |> Enum.map(& &1["name"]) |> Enum.uniq() |> Enum.map(&isolated/1)
    sentence = if match?([_one], names), do: said["carried_one"], else: said["carried_many"]

    fill(sentence, %{"credited" => listed(names), "other" => other.label})
  end

  # Each reason deciding gives, in words. A reason with no clause raises: it is something
  # the engine refuses that nobody has said how to tell a person.
  defp refused(:kept_is_no_holding, kept, _other, _words),
    do: "#{kept.label} is an edition rather than a file, so there is no file to hold twice."

  defp refused(:other_is_no_holding, _kept, other, _words),
    do: "#{other.label} is an edition rather than a file, so there is no file to hold twice."

  defp refused(:already_one_manifestation, _kept, _other, words),
    do: "They are already one #{words.nouns.manifestation}."

  defp refused(:already_one_expression, _kept, _other, words),
    do: "They are already one #{words.nouns.expression}."

  defp refused(:kept_embodies_no_expression, kept, _other, words),
    do: "#{kept.label} is not a #{words.nouns.expression} of anything yet."

  defp refused(:other_embodies_no_expression, _kept, other, words),
    do: "#{other.label} is not a #{words.nouns.expression} of anything yet."

  defp refused(:kept_embodies_several_expressions, kept, _other, words),
    do:
      "#{kept.label} holds several #{words.expressions}, so which one this would be is not said."

  defp refused(:other_embodies_several_expressions, _kept, other, words),
    do:
      "#{other.label} holds several #{words.expressions}, so which one this would be is not said."

  defp refused(:kept_realizes_several_works, kept, _other, words),
    do: "#{kept.label} is more than one #{words.nouns.work}, so which it would join is not said."

  defp fill(sentence, values) do
    Regex.replace(~r/\{([a-z]+)\}/, sentence, fn whole, key ->
      case Map.fetch(values, key) do
        {:ok, value} -> value
        :error -> raise ArgumentError, "#{whole} in #{inspect(sentence)} has nothing to fill it"
      end
    end)
  end
end
