defmodule Pluteus.Dedup.Sets.Places do
  @moduledoc "Sets of copies, gathered by what carries them or the folders they lie in."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.ManifestationPart
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Dedup.Sets.Copies
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.Registry
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Repo
  alias Pluteus.Representation.ComposedName
  alias Pluteus.Serials

  @doc "The places the sets lie in, most bytes repeated first."
  @spec gathered([Copies.set()]) :: [map()]
  def gathered(sets) do
    carrying = sets |> Enum.flat_map(& &1.copies) |> carrying()

    sets
    |> Enum.map(fn set -> %{set | copies: Enum.map(set.copies, &seated(&1, carrying))} end)
    |> Enum.group_by(fn set ->
      set.copies |> Enum.map(& &1.base) |> Enum.uniq() |> Enum.sort()
    end)
    |> Enum.map(fn {bases, sets} -> place(bases, sets, carrying) end)
    |> Enum.sort_by(&{-&1.bytes, &1.key})
  end

  defp carrying(copies) do
    manifestations = copies |> Enum.map(& &1.manifestation_id) |> Enum.uniq()
    described = described(manifestations)
    subjects = Enum.uniq(manifestations ++ Map.values(described))
    chains = chains(subjects)
    wholes = for {_id, [_ | _] = chain} <- chains, uniq: true, do: List.last(chain).whole
    works = Catalog.works_of_many(Enum.uniq(subjects ++ wholes))

    %{
      described: described,
      chains: chains,
      gathering: gathering(subjects),
      works: works,
      categories: works |> Map.values() |> Enum.uniq() |> Entries.categories_of()
    }
  end

  defp described(manifestation_ids) do
    links = [Place.extra_link() | Enum.map(Registry.companion_kinds(), &Place.companion_link/1)]

    Map.new(
      Repo.all(
        from l in Association,
          where: l.subject_id in ^manifestation_ids and l.refinement in ^links,
          distinct: l.subject_id,
          order_by: [l.subject_id, l.object_id],
          select: {l.subject_id, l.object_id}
      )
    )
  end

  defp gathering(manifestation_ids) do
    MapSet.new(
      Repo.all(
        from p in ManifestationPart,
          where: p.whole_id in ^manifestation_ids,
          distinct: true,
          select: p.whole_id
      )
    )
  end

  defp chains(ids), do: climbed(Map.new(ids, &{&1, []}), Map.new(ids, &{&1, &1}))

  defp climbed(chains, outermost) do
    carriers = outermost |> Map.values() |> Enum.uniq() |> carriers()
    above = for {id, at} <- outermost, carrier = carriers[at], into: %{}, do: {id, carrier}

    if above == %{},
      do: chains,
      else:
        climbed(
          Map.merge(chains, above, fn _id, chain, carrier -> chain ++ [carrier] end),
          Map.new(above, fn {id, carrier} -> {id, carrier.whole} end)
        )
  end

  defp carriers(part_ids) do
    Map.new(
      Repo.all(
        from p in ManifestationPart,
          where: p.part_id in ^part_ids,
          where: p.whole_id not in subquery(from r in RecycledRes, select: r.res_id),
          where: p.whole_id not in subquery(from t in Tombstone, select: t.res_id),
          distinct: p.part_id,
          order_by: [p.part_id, p.whole_id],
          select: {p.part_id, %{whole: p.whole_id, position: p.position}}
      )
    )
  end

  defp seated(copy, carrying) do
    work = carrying.works[copy.manifestation_id]
    category = work && carrying.categories[work]
    subject = Map.get(carrying.described, copy.manifestation_id, copy.manifestation_id)

    copy
    |> Map.merge(%{
      work_id: work,
      category: category,
      companion?: category in Registry.companion_kinds()
    })
    |> Map.merge(seat(copy, subject, Map.fetch!(carrying.chains, subject), carrying))
  end

  defp seat(copy, _subject, [%{position: position} | above] = chain, carrying) do
    whole = List.last(chain).whole
    stride = Registry.season_stride(carrying.categories[carrying.works[whole]])
    {season, number} = numbered(position, stride, copy.file)

    %{
      base: {:whole, whole, season},
      placed?: position != nil,
      season: season,
      disc: disc(above),
      number: number
    }
  end

  defp seat(copy, subject, [], carrying) do
    base =
      cond do
        subject in carrying.gathering -> {:whole, subject, nil}
        copy.directory -> {:folder, copy.root, copy.directory}
        true -> {:item, copy.manifestation_id, nil}
      end

    %{base: base, placed?: false, season: nil, disc: nil, number: nil}
  end

  defp disc([%{position: position} | _above]), do: position
  defp disc([]), do: nil

  defp numbered(nil, stride, file) when is_integer(stride) and is_binary(file) do
    case Registry.file_name_number(file) do
      nil -> {nil, nil}
      %{"season" => season, "episode" => episode} -> {counted(season), counted(episode)}
    end
  end

  defp numbered(position, stride, _file), do: Serials.seasoned(position, stride)

  defp counted(digits) do
    case String.to_integer(digits) do
      0 -> nil
      number -> number
    end
  end

  defp place(bases, sets, carrying) do
    {sides, sets} = sided(bases, sets)
    copies = Enum.flat_map(sets, & &1.copies)
    held = Enum.frequencies_by(copies, & &1.side)

    %{
      key: Copies.token(bases),
      sides:
        for side <- sides do
          work = side.whole && carrying.works[side.whole]

          Map.merge(side, %{
            work_id: work,
            category: work && carrying.categories[work],
            copies: Map.fetch!(held, side.key)
          })
        end,
      rows: Enum.sort_by(sets, &row_order/1),
      sets: length(sets),
      copies: length(copies),
      bytes: Enum.sum_by(sets, & &1.bytes)
    }
  end

  defp row_order(%{copies: [first | _rest], id: id}),
    do: {first.season || 0, first.disc || 0, is_nil(first.number), first.number, first.file, id}

  defp sided([base], sets) do
    case folders(sets) do
      [_, _ | _] = folders -> by_folder(base, folders, sets)
      _not_the_same_folders -> by_copy(base, sets)
    end
  end

  defp sided(bases, sets) do
    sides = bases |> Enum.map(&side/1) |> Enum.sort_by(&side_order/1)

    {sides,
     put_sides(sides, sets, fn set -> Enum.map(set.copies, &{&1, Copies.token(&1.base)}) end)}
  end

  defp by_folder(base, folders, sets) do
    sides =
      for {root, directory} = folder <- folders do
        %{side(base) | key: Copies.token(folder), kind: :folder, root: root, directory: directory}
      end

    {sides,
     put_sides(sides, sets, fn set ->
       Enum.zip(set.copies, set |> parted_folders() |> Enum.map(&Copies.token/1))
     end)}
  end

  defp by_copy(base, sets) do
    fewest = sets |> Enum.map(&length(&1.copies)) |> Enum.min()

    sides = for number <- 1..fewest, do: %{side(base) | key: to_string(number), kind: :copy}

    {sides,
     put_sides(sides, sets, fn set ->
       set.copies
       |> Enum.sort_by(&copy_order/1)
       |> Enum.with_index(1)
       |> Enum.map(fn {copy, number} -> {copy, to_string(min(number, fewest))} end)
     end)}
  end

  defp put_sides(sides, sets, side_of_each) do
    order = sides |> Enum.map(& &1.key) |> Enum.with_index() |> Map.new()

    for set <- sets do
      copies =
        for({copy, side} <- side_of_each.(set), do: Map.put(copy, :side, side))
        |> Enum.sort_by(&{Map.fetch!(order, &1.side), copy_order(&1)})

      set |> Map.put(:copies, copies) |> Map.put(:id, id(set.pairs, copies))
    end
  end

  defp id(pairs, copies),
    do: Copies.token({Enum.map(pairs, & &1.id), Enum.map(copies, &{&1.id, &1.side})})

  defp copy_order(copy),
    do: {not copy.placed?, copy.root || "", copy.directory || "", copy.file || "", copy.id}

  defp side({:whole, whole, season} = base),
    do: %{
      key: Copies.token(base),
      kind: :whole,
      whole: whole,
      season: season,
      root: nil,
      directory: nil
    }

  defp side({:folder, root, directory} = base),
    do: %{
      key: Copies.token(base),
      kind: :folder,
      whole: nil,
      season: nil,
      root: root,
      directory: directory
    }

  defp side({:item, _manifestation, nil} = base),
    do: %{
      key: Copies.token(base),
      kind: :copy,
      whole: nil,
      season: nil,
      root: nil,
      directory: nil
    }

  defp side_order(side),
    do: {side.kind != :whole, side.season || 0, side.root || "", side.directory || "", side.key}

  defp folders(sets) do
    case sets
         |> Enum.map(&(&1 |> parted_folders() |> Enum.uniq() |> Enum.sort()))
         |> Enum.uniq() do
      [folders] -> folders
      _several -> []
    end
  end

  defp parted_folders(%{copies: copies}) do
    below =
      for copy <- copies, do: (copy.directory || "") |> Path.split() |> Enum.reverse()

    for {copy, above} <- Enum.zip(copies, parted(below)) do
      {copy.root, above |> Enum.reverse() |> joined()}
    end
  end

  defp parted(paths) do
    with true <- Enum.all?(paths, &match?([_, _ | _], &1)),
         [_shared] <- paths |> Enum.map(&hd/1) |> Enum.uniq() do
      paths |> Enum.map(&tl/1) |> parted()
    else
      _parted -> paths
    end
  end

  defp joined([]), do: nil
  defp joined(segments), do: Path.join(segments)

  @doc "Places with the names a profile sees, and which of their sets name different things."
  @spec named([map()], Profile.t()) :: [map()]
  def named(places, %Profile{} = profile) do
    names = names(places, profile)

    for place <- places do
      rows =
        for row <- place.rows do
          copies = Enum.map(row.copies, &named_copy(&1, names))
          row |> Map.put(:copies, copies) |> Map.put(:different?, different?(copies))
        end

      sides = Enum.map(place.sides, &Map.put(&1, :name, side_name(&1, rows, names)))

      Map.merge(place, %{
        name: hd(sides).name,
        sides: sides,
        rows: rows,
        different: Enum.count(rows, & &1.different?)
      })
    end
  end

  defp names(places, profile) do
    copies = for place <- places, row <- place.rows, copy <- row.copies, do: copy
    wholes = for place <- places, side <- place.sides, side.whole, do: side.work_id || side.whole
    shown = Enum.uniq(wholes ++ Enum.map(copies, &subject/1))

    resolved = Resolution.resolve_many(shown ++ Enum.map(copies, & &1.asset_id), profile)

    unnamed =
      Repo.all(from r in Res, where: r.id in ^Enum.reject(shown, &is_map_key(resolved, &1)))

    resolved
    |> Map.new(fn {id, nomen} -> {id, nomen.nomen_string} end)
    |> Map.merge(ComposedName.for_many(unnamed, profile))
  end

  defp subject(copy), do: copy.work_id || copy.manifestation_id

  defp named_copy(copy, names) do
    name = Map.fetch!(names, subject(copy))
    files = for file <- [copy.file, names[copy.asset_id]], file, do: Path.rootname(file)

    Map.merge(copy, %{name: name, stated?: name not in files})
  end

  defp side_name(%{whole: whole} = side, _rows, names) when is_binary(whole),
    do: Map.fetch!(names, side.work_id || whole)

  defp side_name(%{key: key}, [%{copies: copies}], _names),
    do: Enum.find(copies, &(&1.side == key)).name

  defp side_name(%{root: root, directory: "."}, _rows, _names), do: root
  defp side_name(%{directory: directory}, _rows, _names), do: Path.basename(directory)

  defp different?([_only]), do: false

  defp different?([copy | rest]),
    do: Enum.any?(rest, &told_apart?(copy, &1)) or different?(rest)

  defp told_apart?(one, other) do
    (one.stated? and other.stated? and folded(one.name) != folded(other.name)) or
      (whole(one) == whole(other) and numbered_apart?(one, other))
  end

  defp whole(%{base: {kind, whole, _season}}), do: {kind, whole}

  defp numbered_apart?(%{number: number} = one, %{number: other_number} = other)
       when is_integer(number) and is_integer(other_number),
       do: {one.season, one.disc, number} != {other.season, other.disc, other_number}

  defp numbered_apart?(_one, _other), do: false

  defp folded(name) do
    case String.replace(String.downcase(name), ~r/[^\p{L}\p{N}]+/u, "") do
      "" -> name
      folded -> folded
    end
  end
end
