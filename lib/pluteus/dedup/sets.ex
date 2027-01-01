defmodule Pluteus.Dedup.Sets do
  @moduledoc "Files held more than once, as sets of identical copies gathered by place and decided together."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Dedup.Sets.Copies
  alias Pluteus.Dedup.Sets.Places
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Repo

  @page 50
  @longest_decision :timer.minutes(10)

  @typedoc "How much waits: the sets and the bytes they repeat, and the pairs that are not of identical bytes."
  @type counts :: %{
          places: non_neg_integer(),
          sets: non_neg_integer(),
          copies: non_neg_integer(),
          bytes: non_neg_integer(),
          pairs: non_neg_integer()
        }

  @typedoc "One side of a place: a whole or a season of one, a folder, or the copies of one order."
  @type side :: %{
          key: String.t(),
          kind: :whole | :folder | :copy,
          name: String.t(),
          whole: Ecto.UUID.t() | nil,
          work_id: Ecto.UUID.t() | nil,
          category: String.t() | nil,
          season: pos_integer() | nil,
          root: String.t() | nil,
          directory: String.t() | nil,
          copies: pos_integer()
        }

  @typedoc "One file of a set, as what it is catalogued."
  @type copy :: %{
          id: Ecto.UUID.t(),
          side: String.t(),
          work_id: Ecto.UUID.t() | nil,
          manifestation_id: Ecto.UUID.t(),
          category: String.t() | nil,
          name: String.t(),
          season: pos_integer() | nil,
          disc: pos_integer() | nil,
          number: non_neg_integer() | nil,
          root: String.t() | nil,
          directory: String.t() | nil,
          file: String.t() | nil,
          size: non_neg_integer(),
          missing?: boolean()
        }

  @typedoc "One set, its copies in the order of the sides."
  @type row :: %{
          id: String.t(),
          size: non_neg_integer(),
          bytes: non_neg_integer(),
          different?: boolean(),
          copies: [copy(), ...]
        }

  @type place :: %{
          key: String.t(),
          name: String.t(),
          sides: [side(), ...],
          sets: pos_integer(),
          copies: pos_integer(),
          bytes: non_neg_integer(),
          different: non_neg_integer()
        }

  @typedoc "One of several in order, and the keys either side of it."
  @type position :: %{
          position: pos_integer(),
          of: pos_integer(),
          previous: String.t() | nil,
          next: String.t() | nil
        }

  @typedoc "The side a place keeps, or that its copies stay apart."
  @type choice :: {:keep, String.t()} | :apart

  @typedoc "What a decision does: the copy each set keeps, those joined to it and those left apart, and what goes to the recycle bin."
  @type outcome :: %{
          sets: [
            %{
              id: String.t(),
              kept: Ecto.UUID.t() | nil,
              joined: [Ecto.UUID.t()],
              apart: [Ecto.UUID.t()]
            }
          ],
          pairs: [Ecto.UUID.t()],
          going: [%{id: Ecto.UUID.t(), kind: atom()}]
        }

  @type refusal ::
          :no_sets
          | :no_such_side
          | {:changed_meanwhile, [String.t()]}
          | {Ecto.UUID.t(), term()}

  @doc "How much waits for a decision."
  @spec counts() :: counts()
  def counts do
    {places, pairs} = waiting()
    counted(places, pairs)
  end

  @doc "How many sets and pairs wait for a decision."
  @spec waiting_count() :: non_neg_integer()
  def waiting_count do
    {sets, pairs} = Copies.gathered(Dedup.undecided())
    length(sets) + length(pairs)
  end

  @doc "A page of the places, most bytes repeated first, the first of the pairs, and how much waits in all; takes `limit` and `offset`."
  @spec places(Profile.t(), keyword()) :: %{
          places: [place()],
          first_pair: Ecto.UUID.t() | nil,
          counts: counts()
        }
  def places(%Profile{} = profile, opts \\ []) do
    {places, pairs} = waiting()

    shown =
      places
      |> Enum.slice(Keyword.get(opts, :offset, 0), Keyword.get(opts, :limit, @page))
      |> Places.named(profile)
      |> Enum.map(&Map.delete(&1, :rows))

    %{places: shown, first_pair: first_id(pairs), counts: counted(places, pairs)}
  end

  defp first_id([]), do: nil
  defp first_id([%Candidate{id: id} | _others]), do: id

  @doc "One place with its sets as `rows`, where it stands among the places, and the keys either side of it."
  @spec place(String.t(), Profile.t()) :: {:ok, map()} | {:error, :no_such_place}
  def place(key, %Profile{} = profile) do
    {places, _pairs} = waiting()

    with {:ok, place, position} <- positioned(places, & &1.key, key, :no_such_place) do
      [named] = Places.named([place], profile)
      {:ok, Map.merge(%{named | rows: Enum.map(named.rows, &row/1)}, position)}
    end
  end

  @doc "The undecided pairs that are not of identical bytes, oldest first."
  @spec pairs() :: [Candidate.t()]
  def pairs do
    {_sets, pairs} = Copies.gathered(Dedup.undecided())
    pairs
  end

  @doc "One undecided pair that is not of identical bytes, where it stands among them, and the pairs either side of it."
  @spec pair(Ecto.UUID.t()) :: {:ok, map()} | {:error, :no_such_pair}
  def pair(id) do
    with {:ok, pair, position} <- positioned(pairs(), & &1.id, id, :no_such_pair),
         do: {:ok, Map.put(position, :pair, pair)}
  end

  @doc "What deciding sets of a place would do, without doing it."
  @spec plan(String.t(), [String.t()], choice(), Ecto.UUID.t()) ::
          {:ok, outcome()} | {:error, refusal()}
  def plan(key, set_ids, choice, principal_id) do
    Repo.transaction(
      fn ->
        case decided(key, set_ids, choice, principal_id, DateTime.utc_now(), & &1.moving) do
          {:error, reason} -> Repo.rollback({:refused, reason})
          outcome -> Repo.rollback({:planned, outcome})
        end
      end,
      timeout: @longest_decision
    )
    |> case do
      {:error, {:planned, outcome}} -> {:ok, outcome}
      {:error, {:refused, reason}} -> {:error, reason}
    end
  end

  @doc "Decides sets of a place, all or none, each pair as a decision of its own; takes `now`."
  @spec decide(String.t(), [String.t()], choice(), Ecto.UUID.t(), keyword()) ::
          {:ok, outcome()} | {:error, refusal()}
  def decide(key, set_ids, choice, principal_id, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    Repo.transaction(
      fn ->
        case decided(key, set_ids, choice, principal_id, now, &(&1.moving ++ &1.recorded)) do
          {:error, reason} -> Repo.rollback(reason)
          outcome -> outcome
        end
      end,
      timeout: @longest_decision
    )
  end

  defp waiting do
    {sets, pairs} = Copies.gathered(Dedup.undecided())
    {Places.gathered(sets), pairs}
  end

  defp counted(places, pairs) do
    %{
      places: length(places),
      sets: Enum.sum_by(places, & &1.sets),
      copies: Enum.sum_by(places, & &1.copies),
      bytes: Enum.sum_by(places, & &1.bytes),
      pairs: length(pairs)
    }
  end

  defp positioned(all, key_of, key, missing) do
    keys = Enum.map(all, key_of)

    case Enum.find_index(keys, &(&1 == key)) do
      nil ->
        {:error, missing}

      index ->
        {:ok, Enum.at(all, index),
         %{
           position: index + 1,
           of: length(all),
           previous: if(index > 0, do: Enum.at(keys, index - 1)),
           next: Enum.at(keys, index + 1)
         }}
    end
  end

  @copy_fields ~w(id side work_id manifestation_id category name season disc number root directory file size missing?)a

  defp row(row) do
    row
    |> Map.take([:id, :size, :bytes, :different?])
    |> Map.put(:copies, Enum.map(row.copies, &Map.take(&1, @copy_fields)))
  end

  defp decided(_key, [], _choice, _principal_id, _now, _carrying), do: {:error, :no_sets}

  defp decided(key, set_ids, choice, principal_id, now, carrying) do
    Actor.as(principal_id, fn ->
      :ok = hold_undecided_pairs()

      with {:ok, place} <- chosen(key, set_ids),
           :ok <- offered(place, choice),
           courses = courses(place.rows, choice),
           {:ok, decisions} <-
             courses |> Enum.flat_map(carrying) |> carried_out(principal_id, now) do
        outcome(courses, decisions)
      end
    end)
  end

  defp hold_undecided_pairs do
    _held =
      Repo.all(
        from c in Candidate,
          where: is_nil(c.decision),
          order_by: c.id,
          lock: "FOR UPDATE",
          select: c.id
      )

    :ok
  end

  defp chosen(key, set_ids) do
    {places, _pairs} = waiting()
    place = Enum.find(places, %{rows: []}, &(&1.key == key))

    case set_ids -- Enum.map(place.rows, & &1.id) do
      [] -> {:ok, %{place | rows: Enum.filter(place.rows, &(&1.id in set_ids))}}
      gone -> {:error, {:changed_meanwhile, gone}}
    end
  end

  defp offered(_place, :apart), do: :ok

  defp offered(place, {:keep, side}) do
    if Enum.any?(place.sides, &(&1.key == side)), do: :ok, else: {:error, :no_such_side}
  end

  defp courses(sets, :apart) do
    for set <- sets do
      %{
        set: %{id: set.id, kept: nil, joined: [], apart: ids(set.copies)},
        moving: [],
        recorded: Enum.map(set.pairs, &{&1.id, :distinct, []})
      }
    end
  end

  defp courses(sets, {:keep, side}) do
    apart = decided_apart(sets)
    Enum.map(sets, &one_kept(&1, side, apart))
  end

  defp one_kept(set, side, apart) do
    kept =
      set.copies
      |> Enum.filter(&(&1.side == side))
      |> Enum.min_by(&if(&1.missing?, do: 1, else: 0))

    level = level(set.copies)
    {steps, one} = joining([kept.manifestation_id], set.pairs, apart, [])
    stepped = MapSet.new(steps, fn {pair, _half} -> pair.id end)
    {joined, apart} = Enum.split_with(set.copies, &(&1.manifestation_id in one))

    %{
      set: %{id: set.id, kept: kept.id, joined: ids(joined) -- [kept.id], apart: ids(apart)},
      moving: for({pair, half} <- steps, do: {pair.id, level, [kept: half, follow: true]}),
      recorded:
        for(
          pair <- set.pairs,
          pair.id not in stepped,
          decision = following(pair, one, level),
          do: decision
        )
    }
  end

  defp following(pair, one, level) do
    case {pair.left.manifestation_id in one, pair.right.manifestation_id in one} do
      {true, true} -> {pair.id, level, [kept: pair.left_id, follow: true]}
      {false, false} -> nil
      _one_of_them -> {pair.id, :distinct, []}
    end
  end

  defp level(copies) do
    if Enum.any?(copies, & &1.companion?), do: :same_expression, else: :same_manifestation
  end

  defp joining(one, pairs, apart, steps) do
    case Enum.find_value(one, fn at -> Enum.find_value(pairs, &step(&1, at, one, apart)) end) do
      nil -> {Enum.reverse(steps), one}
      {pair, half, next} -> joining(one ++ [next], pairs, apart, [{pair, half} | steps])
    end
  end

  defp step(pair, at, one, apart) do
    case {pair.left.manifestation_id, pair.right.manifestation_id} do
      {^at, next} -> if joins?(next, one, apart), do: {pair, pair.left_id, next}
      {next, ^at} -> if joins?(next, one, apart), do: {pair, pair.right_id, next}
      _elsewhere -> nil
    end
  end

  defp joins?(next, one, apart),
    do: next not in one and not Enum.any?(one, &(Enum.sort([&1, next]) in apart))

  defp decided_apart(sets) do
    manifestations = for set <- sets, copy <- set.copies, uniq: true, do: copy.manifestation_id

    carried =
      Map.new(
        Repo.all(
          from d in DigitalItem,
            where: d.manifestation_id in ^manifestations,
            select: {d.id, d.manifestation_id}
        )
      )

    halves = Map.merge(carried, Map.new(manifestations, &{&1, &1}))
    ids = Map.keys(halves)

    MapSet.new(
      Repo.all(
        from c in Candidate,
          where: c.decision == :distinct and c.left_id in ^ids and c.right_id in ^ids,
          select: {c.left_id, c.right_id}
      ),
      fn {left, right} -> Enum.sort([halves[left], halves[right]]) end
    )
  end

  defp carried_out(steps, principal_id, now) do
    Enum.reduce_while(steps, {:ok, []}, fn {id, decision, opts}, {:ok, decisions} ->
      case Dedup.decide(id, decision, principal_id, [now: now] ++ opts) do
        {:ok, decided} -> {:cont, {:ok, [decided | decisions]}}
        {:error, reason} -> {:halt, {:error, {id, reason}}}
      end
    end)
  end

  defp outcome(courses, decisions) do
    recyclings = for %{moved: %{"recycled" => recycled}} <- decisions, id <- recycled, do: id

    %{
      sets: Enum.map(courses, & &1.set),
      pairs: for(course <- courses, {id, _, _} <- course.moving ++ course.recorded, do: id),
      going:
        Repo.all(
          from b in RecycledRes,
            join: r in Res,
            on: r.id == b.res_id,
            where: b.recycling_id in ^recyclings,
            order_by: r.id,
            select: %{id: r.id, kind: r.kind}
        )
    }
  end

  defp ids(copies), do: Enum.map(copies, & &1.id)
end
