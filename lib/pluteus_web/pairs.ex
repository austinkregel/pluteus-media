defmodule PluteusWeb.Pairs do
  @moduledoc "What a pair of holdings is said to be, and what deciding it at each level does."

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

  @level_nouns %{
    same_work: :work,
    same_expression: :expression,
    same_manifestation: :manifestation,
    same_holding: :digital_item
  }

  @going_order [:digital_item, :item, :manifestation, :expression, :work]

  @carried_along [:nomen, :asset, :address, :annotation]

  @typedoc "One half of a pair, as the findings surface draws it."
  @type half :: %{
          id: Ecto.UUID.t(),
          work_id: Ecto.UUID.t() | nil,
          own_work_id: Ecto.UUID.t() | nil,
          manifestation_id: Ecto.UUID.t(),
          name: String.t(),
          label: String.t(),
          at: String.t(),
          category: String.t() | nil
        }

  @doc "The levels a decision may name, widest first."
  @spec levels() :: [Dedup.level()]
  def levels, do: @levels

  @doc "A pair's card: its halves, its words, who raised it and what happened to it."
  @spec card(Candidate.t(), Profile.t()) :: map()
  def card(%Candidate{} = candidate, %Profile{} = profile) do
    [card] = cards([candidate], profile)
    card
  end

  @doc "Every pair's card, in order."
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

    for candidate <- candidates,
        do: candidate |> holdings_card(found) |> Map.put(:profile, profile)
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

  @doc "The levels a card's pair may be decided at."
  @spec levels_of(map()) :: [Dedup.level()]
  def levels_of(%{kind: :agents}), do: [:same_agent]
  def levels_of(%{kind: :holdings}), do: @levels

  @doc "What deciding the pair at each level would do, keeping the half named kept."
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

        {:error, {kind, _standing} = reason} when kind in [:position_taken, :follows] ->
          %{level: level, label: label, refused: standing(reason, card.profile)}

        {:error, reason} ->
          %{level: level, label: label, refused: refused(reason, kept, other, card.words)}
      end
    end
  end

  @doc "What keeps a decision as it is: what holds a position it cleared, or the pair it follows."
  @spec standing({:position_taken, Ecto.UUID.t()} | {:follows, [Ecto.UUID.t()]}, Profile.t()) ::
          String.t()
  def standing({:position_taken, holder}, profile) do
    [name] = names_as_works([holder], profile)
    "Position held by #{name}"
  end

  def standing({:follows, [first | others]}, profile) do
    [kept, joined] = Candidate |> Repo.get!(first) |> made_one() |> names_as_works(profile)
    followed = "Follows #{kept} and #{joined}"

    if others == [], do: followed, else: "#{followed} · #{length(others)} more"
  end

  defp made_one(%Candidate{decision: :same_manifestation, moved: moved}),
    do: [moved["kept"], moved["manifestation"]]

  defp made_one(%Candidate{decision: :same_expression, moved: moved}),
    do: [moved["kept"], moved["from_work"]]

  defp names_as_works(res_ids, profile) do
    works = Catalog.works_of_many(res_ids)
    named = Enum.map(res_ids, &Map.get(works, &1, &1))
    names = named |> Enum.uniq() |> names(profile)

    for id <- named, do: names |> Map.fetch!(id) |> isolated()
  end

  @doc "The noun a level makes the two one of."
  @spec noun(map(), Dedup.level()) :: String.t()
  def noun(%{kind: :agents} = card, :same_agent), do: card.words.noun
  def noun(card, level), do: Map.fetch!(card.words.nouns, Map.fetch!(@level_nouns, level))

  @doc "Splits the halves into the one named by kept_id and the other."
  @spec kept_and_other([map()], Ecto.UUID.t()) :: {map(), map()}
  def kept_and_other([%{id: id} = kept, other], id), do: {kept, other}
  def kept_and_other([other, %{id: id} = kept], id), do: {kept, other}

  @doc "How long the recycle bin holds what a decision empties, in days."
  @spec window_days() :: pos_integer()
  def window_days, do: Lifecycle.window_days()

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
      manifestation_id: manifestation,
      name: name,
      label: label,
      at: at,
      category: category
    }
  end

  defp at(_manifestation, work_id, category) when is_binary(work_id),
    do: Members.path(%{work_id: work_id, category: category})

  defp at(manifestation, nil, _category), do: Members.path(%{manifestation_id: manifestation})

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

  defp names(ids, profile) do
    resolved = Resolution.resolve_many(ids, profile)
    unnamed = Repo.all(from r in Res, where: r.id in ^(ids -- Map.keys(resolved)))
    composed = ComposedName.for_many(unnamed, profile)

    Map.new(ids, fn id ->
      {id, if(resolved[id], do: resolved[id].nomen_string, else: Map.fetch!(composed, id))}
    end)
  end

  defp shared_category([%{category: category}, %{category: category}])
       when is_binary(category),
       do: category

  defp shared_category(_halves), do: nil

  defp attempted(%Candidate{signal: :member, raised_by: principal}, proposers),
    do: proposed(Map.fetch!(proposers, principal))

  defp attempted(%Candidate{signal: :digest}, _proposers), do: "Byte comparison"

  defp attempted(%Candidate{signal: :external_identifier}, _proposers),
    do: "Identifier comparison"

  defp attempted(%Candidate{signal: :perceptual}, _proposers), do: "Picture comparison"

  defp attempted(%Candidate{signal: :matching, source: source}, _proposers),
    do: "Matching against #{Matching.name!(source)}"

  @doc "Who proposed a pair, said as the attempt that raised it."
  @spec proposed(String.t() | nil) :: String.t()
  def proposed(nil), do: "Proposed · No person"
  def proposed(person), do: "Proposed by #{person}"

  @doc "The person behind a principal who proposed or decided a pair, or nil where it has none."
  @spec proposer(Ecto.UUID.t(), Profile.t()) :: String.t() | nil
  def proposer(principal_id, profile),
    do: [principal_id] |> proposers(profile) |> Map.fetch!(principal_id)

  @doc "The people behind the principals who proposed pairs, keyed by principal, nil where none."
  @spec proposers([Ecto.UUID.t()], Profile.t()) :: %{Ecto.UUID.t() => String.t() | nil}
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
        nil -> {principal, nil}
        person -> {principal, isolated(Map.fetch!(names, person).nomen_string)}
      end
    end)
  end

  defp happened(%Candidate{decision: nil, signal: :digest}, _halves, _words), do: "Same bytes"

  defp happened(%Candidate{decision: nil, signal: :external_identifier}, _halves, _words),
    do: "Same identifier"

  defp happened(%Candidate{decision: nil}, _halves, _words), do: "May be the same"

  defp happened(%Candidate{decision: level, signal: :matching}, _halves, words)
       when level in @levels do
    noun = Map.fetch!(words.nouns, Map.fetch!(@level_nouns, level))

    "Same #{noun} identifier · one #{noun} now"
  end

  defp happened(%Candidate{decision: level}, _halves, words) when level in @levels,
    do: "One #{Map.fetch!(words.nouns, Map.fetch!(@level_nouns, level))} now"

  defp happened(%Candidate{decision: :distinct}, _halves, _words), do: "Decided not the same"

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

  defp refused(:kept_is_no_holding, kept, _other, _words),
    do: "#{kept.label} is an edition, not a file"

  defp refused(:other_is_no_holding, _kept, other, _words),
    do: "#{other.label} is an edition, not a file"

  defp refused(:already_one_manifestation, _kept, _other, words),
    do: "Already one #{words.nouns.manifestation}"

  defp refused(:already_one_expression, _kept, _other, words),
    do: "Already one #{words.nouns.expression}"

  defp refused(:kept_embodies_no_expression, kept, _other, words),
    do: "#{kept.label} is not yet a #{words.nouns.expression} of anything"

  defp refused(:other_embodies_no_expression, _kept, other, words),
    do: "#{other.label} is not yet a #{words.nouns.expression} of anything"

  defp refused(:kept_embodies_several_expressions, kept, _other, words),
    do: "#{kept.label} holds several #{words.expressions}"

  defp refused(:other_embodies_several_expressions, _kept, other, words),
    do: "#{other.label} holds several #{words.expressions}"

  defp refused(:kept_realizes_several_works, kept, _other, words),
    do: "#{kept.label} is more than one #{words.nouns.work}"

  defp fill(sentence, values) do
    Regex.replace(~r/\{([a-z]+)\}/, sentence, fn whole, key ->
      case Map.fetch(values, key) do
        {:ok, value} -> value
        :error -> raise ArgumentError, "#{whole} in #{inspect(sentence)} has nothing to fill it"
      end
    end)
  end
end
