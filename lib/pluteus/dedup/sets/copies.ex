defmodule Pluteus.Dedup.Sets.Copies do
  @moduledoc "Undecided pairs of identical bytes, gathered into sets of copies."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Res
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Repo

  @typedoc "One holding of a set's bytes, and the file it was acquired as."
  @type copy :: %{
          id: Ecto.UUID.t(),
          manifestation_id: Ecto.UUID.t(),
          asset_id: Ecto.UUID.t(),
          digests: [String.t() | nil],
          size: non_neg_integer(),
          root: String.t() | nil,
          directory: String.t() | nil,
          file: String.t() | nil,
          missing?: boolean()
        }

  @typedoc "An undecided pair, and the holding each of its halves is."
  @type pair :: %{
          id: Ecto.UUID.t(),
          left_id: Ecto.UUID.t(),
          right_id: Ecto.UUID.t(),
          left: copy(),
          right: copy()
        }

  @type set :: %{
          pairs: [pair()],
          copies: [copy()],
          size: non_neg_integer(),
          bytes: non_neg_integer()
        }

  @doc "The sets a list of undecided pairs makes, and the pairs that are not of identical bytes, in the order given."
  @spec gathered([Candidate.t()]) :: {[set()], [Candidate.t()]}
  def gathered(undecided) do
    holdings = undecided |> Enum.flat_map(&[&1.left_id, &1.right_id]) |> Enum.uniq() |> holdings()
    copies = holdings |> Map.values() |> Enum.uniq() |> copies()
    halves = Map.new(holdings, fn {half, holding} -> {half, copies[holding]} end)

    {same, others} =
      Enum.split_with(undecided, &same_bytes?(halves[&1.left_id], halves[&1.right_id]))

    {same |> Enum.map(&pair(&1, halves)) |> sets(), others}
  end

  @doc "A short name for a term, fit for a URL."
  @spec token(term()) :: String.t()
  def token(term) do
    digest = :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))

    digest |> binary_part(0, 12) |> Base.url_encode64(padding: false)
  end

  defp same_bytes?(%{id: same}, %{id: same}), do: false
  defp same_bytes?(%{digests: same}, %{digests: same}), do: Enum.all?(same)
  defp same_bytes?(_left, _right), do: false

  defp pair(candidate, halves) do
    %{
      id: candidate.id,
      left_id: candidate.left_id,
      right_id: candidate.right_id,
      left: Map.fetch!(halves, candidate.left_id),
      right: Map.fetch!(halves, candidate.right_id)
    }
  end

  defp sets(pairs) do
    neighbours =
      pairs
      |> Enum.flat_map(&[{&1.left.id, &1.right.id}, {&1.right.id, &1.left.id}])
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    first_of =
      neighbours
      |> Map.keys()
      |> Enum.sort()
      |> Enum.reduce(%{}, fn id, first_of ->
        if is_map_key(first_of, id), do: first_of, else: reached([id], id, neighbours, first_of)
      end)

    pairs
    |> Enum.group_by(&Map.fetch!(first_of, &1.left.id))
    |> Enum.map(fn {_first, pairs} -> set(pairs) end)
  end

  defp reached([], _first, _neighbours, first_of), do: first_of

  defp reached([id | rest], first, neighbours, first_of) do
    new = neighbours |> Map.fetch!(id) |> Enum.reject(&is_map_key(first_of, &1)) |> Enum.uniq()

    reached(
      new ++ rest,
      first,
      neighbours,
      Map.merge(first_of, Map.new([id | new], &{&1, first}))
    )
  end

  defp set(pairs) do
    copies = pairs |> Enum.flat_map(&[&1.left, &1.right]) |> Enum.uniq() |> Enum.sort_by(& &1.id)
    present = Enum.count(copies, &(not &1.missing?))
    size = hd(copies).size

    %{
      pairs: Enum.sort_by(pairs, & &1.id),
      copies: copies,
      size: size,
      bytes: max(present - 1, 0) * size
    }
  end

  defp holdings(half_ids) do
    kinds = Repo.all(from r in Res, where: r.id in ^half_ids, select: {r.id, r.kind})
    manifestations = for {id, :manifestation} <- kinds, do: id

    carried =
      Repo.all(
        from d in DigitalItem,
          where: d.manifestation_id in ^manifestations,
          where: d.id not in subquery(recycled()),
          where: d.id not in subquery(purged()),
          select: {d.manifestation_id, d.id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    sole = for {manifestation, [only]} <- carried, into: %{}, do: {manifestation, only}

    for {id, :digital_item} <- kinds, into: sole, do: {id, id}
  end

  defp copies(holding_ids) do
    Repo.all(
      from a in Asset,
        join: d in DigitalItem,
        on: d.id == a.digital_item_id,
        left_join: q in Acquisition,
        on: q.id == a.id,
        where: a.digital_item_id in ^holding_ids,
        where: a.id in subquery(acquired()),
        where: a.id not in subquery(recycled()),
        where: a.id not in subquery(purged()),
        order_by: [asc_nulls_first: a.part_sequence, asc: a.id],
        select: %{
          holding: d.id,
          manifestation: d.manifestation_id,
          asset: a.id,
          digest: a.digest,
          size: a.size,
          root: q.root,
          directory: q.inbox_directory,
          path: q.inbox_path,
          missing_since: q.missing_since
        }
    )
    |> Enum.group_by(& &1.holding)
    |> Map.new(fn {holding, files} -> {holding, copy(holding, files)} end)
  end

  defp copy(holding, [first | _rest] = files) do
    %{
      id: holding,
      manifestation_id: first.manifestation,
      asset_id: first.asset,
      digests: files |> Enum.map(& &1.digest) |> Enum.sort(),
      size: Enum.sum_by(files, & &1.size),
      root: first.root,
      directory: first.directory,
      file: first.path && Path.basename(first.path),
      missing?: Enum.any?(files, & &1.missing_since)
    }
  end

  defp acquired, do: from(r in AssetRole, where: r.role_class == :acquired, select: r.asset_id)
  defp recycled, do: from(r in RecycledRes, select: r.res_id)
  defp purged, do: from(t in Tombstone, select: t.res_id)
end
