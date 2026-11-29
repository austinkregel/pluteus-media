defmodule Pluteus.Places do
  @moduledoc """
  Where a work was made, as the catalog records it (spec-01 §6.3's place of capture), and
  the finer places proposed for it and not yet decided (spec-05 §8.5, §9.7).

  A place is read with the places containing it, outward, so a region is said with its
  country and a locality with its region and country: the place recorded is what the
  evidence supported, and the containing places say where that is without claiming
  anything finer ([spec-10] §5.3).

  Each place of capture carries the layer it was written in, which is whether a tool or a
  person put it there ([spec-10] §15.3).
  """

  import Ecto.Query, only: [from: 2, subquery: 1]

  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Res
  alias Pluteus.Corpus.Gazetteer
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Matching.PlaceKey
  alias Pluteus.Repo

  @typedoc "A place a work was made in: the place, the places containing it, and its layer."
  @type captured :: %{
          place_id: Ecto.UUID.t(),
          within: [Ecto.UUID.t()],
          provenance: :seeded | :automatic | :local
        }

  @typedoc "A finer place proposed for a work, and the candidate a person decides it by."
  @type proposed :: %{candidate_id: Ecto.UUID.t(), place_id: Ecto.UUID.t()}

  @doc """
  Every place of capture recorded for a work, a person's first.
  """
  @spec captured(Ecto.UUID.t()) :: [captured()]
  def captured(work_id) do
    refinement = Refinements.name!("place-of-capture")

    Repo.all(
      from a in Association,
        where: a.subject_id == ^work_id and a.refinement == ^refinement,
        select: {a.object_id, a.provenance}
    )
    |> Enum.sort_by(fn {_place, provenance} -> provenance != :local end)
    |> Enum.map(fn {place, provenance} ->
      %{place_id: place, within: within(place, [place]), provenance: provenance}
    end)
  end

  @typedoc "Where a place of capture is on the map, as the gazetteer states it."
  @type positioned :: %{place_id: Ecto.UUID.t(), latitude: float(), longitude: float()}

  @doc """
  Of the given places, those some work is recorded as made in, and where each is: placed
  where the gazetteer the household holds states it is, and otherwise listed as not
  placed. A place a person named is one no gazetteer identifies, and a place the snapshot
  does not hold has no position to read; neither is put anywhere.

  A place only containing others is none of these: drawn at its gazetteer point it would
  stand for everything in it, a country as a dot in its middle.
  """
  @spec mapped([Ecto.UUID.t()]) :: %{placed: [positioned()], unplaced: [Ecto.UUID.t()]}
  def mapped(place_ids) do
    refinement = Refinements.name!("place-of-capture")

    captured =
      Repo.all(
        from a in subquery(Association.in_force()),
          where: a.refinement == ^refinement and a.object_id in ^place_ids,
          distinct: true,
          select: a.object_id
      )

    keys =
      Repo.all(
        from k in PlaceKey, where: k.place_id in ^captured, select: {k.place_id, k.geonameid}
      )
      |> Map.new()

    positions = keys |> Map.values() |> Gazetteer.positions()

    {placed, unplaced} =
      Enum.split_with(captured, &Map.has_key?(positions, Map.get(keys, &1)))

    %{
      placed:
        Enum.map(placed, fn id ->
          {latitude, longitude} = Map.fetch!(positions, Map.fetch!(keys, id))
          %{place_id: id, latitude: latitude, longitude: longitude}
        end),
      unplaced: unplaced
    }
  end

  @doc """
  The places proposed as where a work was made, whose candidates nobody has decided.
  """
  @spec proposed(Ecto.UUID.t()) :: [proposed()]
  def proposed(work_id) do
    Repo.all(
      from c in Candidate,
        where: c.proposed == :place_of_capture and is_nil(c.decision),
        where: c.left_id == ^work_id or c.right_id == ^work_id,
        order_by: c.detected_at,
        select: {c.id, c.left_id, c.right_id}
    )
    |> Enum.map(fn {id, left, right} ->
      %{candidate_id: id, place_id: if(left == work_id, do: right, else: left)}
    end)
  end

  @typedoc "A person's decision about where a work was made, which they may undo."
  @type decided :: %{
          candidate_id: Ecto.UUID.t(),
          place_id: Ecto.UUID.t(),
          decision: :place_of_capture | :distinct
        }

  @doc """
  Every decision a person has made about a place for a work: a proposal taken or
  declined, and a place matching recorded that a person said it was not made in.
  """
  @spec decided(Ecto.UUID.t()) :: [decided()]
  def decided(work_id) do
    Repo.all(
      from c in Candidate,
        join: other in Res,
        on: (other.id == c.left_id or other.id == c.right_id) and other.id != ^work_id,
        where: c.left_id == ^work_id or c.right_id == ^work_id,
        where: other.kind == :place and not is_nil(c.decision),
        order_by: c.decided_at,
        select: {c.id, other.id, c.decision}
    )
    |> Enum.map(fn {id, place, decision} ->
      %{candidate_id: id, place_id: place, decision: decision}
    end)
  end

  # The containing places, nearest first. A place recorded as within one it contains is a
  # catalog that cannot be read, and raises rather than being read as far as it goes.
  defp within(place, met) do
    refinement = Refinements.name!("place-within-place")

    case Repo.all(
           from a in Association,
             where: a.subject_id == ^place and a.refinement == ^refinement,
             order_by: a.object_id,
             limit: 1,
             select: a.object_id
         ) do
      [] ->
        []

      [containing] ->
        if containing in met do
          raise "place #{containing} is recorded as containing itself, through #{inspect(met)}"
        end

        [containing | within(containing, [containing | met])]
    end
  end
end
