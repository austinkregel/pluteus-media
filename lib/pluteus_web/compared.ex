defmodule PluteusWeb.Compared do
  @moduledoc "What the two halves of a pair each state, side by side, and whether they agree."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Extent
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Findings.Registry, as: Findings
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Registry, as: Ingest
  alias Pluteus.Languages
  alias Pluteus.Matching.Registry, as: Matching
  alias Pluteus.Music
  alias Pluteus.Repo
  alias PluteusWeb.HeldTwice
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Surfaces.Agent
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  @roles [author: "Author", narrator: "Narrator", artist: "Artist", album_artist: "Album artist"]
  @units [:millisecond, :page, :word, :character]
  @files_named 3

  @typedoc "One thing stated of either half, what each states of it, and whether they agree."
  @type row :: %{
          key: String.t(),
          label: String.t(),
          stated: [String.t() | nil],
          verdict: :same | :differs | :stated_once
        }

  @typedoc "Every row of a pair, and by half: its album's work, a line about it, and whether a file of it is at hand."
  @type t :: %{
          rows: [row()],
          albums: %{Ecto.UUID.t() => Ecto.UUID.t()},
          beneath: %{Ecto.UUID.t() => String.t() | nil},
          at_hand: %{Ecto.UUID.t() => boolean()}
        }

  @doc "What the halves of a pair's card state."
  @spec of(map()) :: t()
  def of(%{kind: :agents, halves: halves}) do
    stated =
      [
        {"name", "Name", each(halves, & &1.name)},
        {"named_by", "Named", each(halves, & &1.named_by)},
        {"kind", "Kind", each(halves, &Agent.kind_word(&1.kind))},
        {"credited_on", "Credited on", each(halves, & &1.credited)}
      ] ++ identified(each(halves, &[&1.id]))

    %{
      rows: rows(stated, halves),
      albums: %{},
      beneath: each(halves, &"#{Agent.kind_word(&1.kind)} · #{&1.credited}"),
      at_hand: each(halves, fn _half -> false end)
    }
  end

  def of(%{kind: :holdings, halves: halves, profile: profile}) do
    manifestations = Enum.map(halves, & &1.manifestation_id)
    places = Music.places(manifestations, profile)
    beings = beings(halves, expressions_in(manifestations))
    files = files(halves)
    formats = formats(files)
    published = published(halves, places)
    years = said_of(published, &String.slice(&1, 0, 4))

    stated =
      [{"title", "Title", each(halves, & &1.name)}] ++
        credited(beings) ++
        placed(halves, places) ++
        identified(beings) ++
        [
          {"language", "Language", spoken(files, "audio")},
          {"subtitles", "Subtitles", spoken(files, "subtitle")},
          {"published", "Published", said_of(published, &Words.date/1)},
          {"length", "Length", lengths(halves)},
          {"format", "Format", formats},
          {"size", "Size", sizes(files)},
          {"folder", "Folder", folders(files)},
          {"file", "File", names(files)}
        ]

    %{
      rows: rows(stated, halves),
      albums:
        for(
          half <- halves,
          %{album: %{work_id: work}} <- [places[half.manifestation_id]],
          into: %{},
          do: {half.id, work}
        ),
      beneath: each(halves, &joined([years[&1.id], formats[&1.id]], " · ")),
      at_hand: each(halves, fn %{id: id} -> Enum.any?(files[id], &is_nil(&1.missing_since)) end)
    }
  end

  defp each(halves, said), do: Map.new(halves, &{&1.id, said.(&1)})

  defp rows(stated, [first, second]) do
    for {key, label, said} <- stated,
        pair = [said[first.id], said[second.id]],
        pair != [nil, nil],
        do: %{key: key, label: label, stated: pair, verdict: verdict(pair)}
  end

  defp verdict([same, same]), do: :same
  defp verdict([first, second]) when is_nil(first) or is_nil(second), do: :stated_once
  defp verdict([_first, _second]), do: :differs

  defp beings(halves, expressions) do
    each(halves, fn half ->
      [half.id, half.manifestation_id, half.own_work_id || half.work_id]
      |> Enum.concat(Map.get(expressions, half.manifestation_id, []))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
    end)
  end

  defp expressions_in(manifestations) do
    Repo.all(
      from e in Embodiment,
        where: e.manifestation_id in ^manifestations,
        order_by: e.expression_id,
        select: {e.manifestation_id, e.expression_id}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp credited(beings) do
    everything = everything(beings)

    credits =
      Repo.all(
        from c in Credit.in_force(),
          where: c.work_id in ^everything or c.expression_id in ^everything,
          order_by: [c.position, c.id],
          select: {coalesce(c.work_id, c.expression_id), c.role, c.name}
      )

    for {role, label} <- @roles do
      names = for {res, ^role, name} <- credits, do: {res, name}
      {Atom.to_string(role), label, belonging(names, beings)}
    end
  end

  defp identified(beings) do
    schemes = Matching.schemes()

    identifiers =
      Repo.all(
        from n in Nomen,
          where: n.res_id in ^everything(beings) and n.scheme in ^schemes,
          order_by: [n.scheme, n.nomen_string],
          select: {n.res_id, n.scheme, n.nomen_string}
      )

    for scheme <- schemes do
      held = for {res, ^scheme, identifier} <- identifiers, do: {res, identifier}
      {scheme, Findings.scheme!(scheme), belonging(held, beings)}
    end
  end

  defp everything(beings), do: beings |> Map.values() |> Enum.concat() |> Enum.uniq()

  defp belonging(stated, beings) do
    Map.new(beings, fn {half, res_ids} ->
      {half, joined(for({res, said} <- stated, res in res_ids, do: said), ", ")}
    end)
  end

  defp placed(halves, places) do
    [
      {"album", "Album", each(halves, &album(places[&1.manifestation_id]))},
      {"track", "Track", each(halves, &track(places[&1.manifestation_id]))}
    ]
  end

  defp album(nil), do: nil
  defp album(%{album: album}), do: album.name

  defp track(nil), do: nil
  defp track(%{track: nil}), do: nil
  defp track(%{track: track}), do: Integer.to_string(track)

  defp published(halves, places) do
    subjects =
      each(halves, fn half ->
        case places[half.manifestation_id] do
          %{album: %{id: album}} -> [half.manifestation_id, album]
          nil -> [half.manifestation_id]
        end
      end)

    refinement = Refinements.name!("time-of-publication-or-manufacture")

    dates =
      Repo.all(
        from a in Association.in_force(),
          join: n in Nomen,
          on: n.res_id == a.object_id and is_nil(n.assigner_id),
          where: a.subject_id in ^everything(subjects) and a.refinement == ^refinement,
          order_by: n.nomen_string,
          select: {a.subject_id, n.nomen_string}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Map.new(subjects, fn {half, res_ids} ->
      {half, res_ids |> Enum.flat_map(&Map.get(dates, &1, [])) |> List.first()}
    end)
  end

  defp said_of(stated, said),
    do: Map.new(stated, fn {half, value} -> {half, value && said.(value)} end)

  defp lengths(halves) do
    extents =
      Map.new(
        Repo.all(
          from e in Extent,
            where: e.res_id in ^Enum.map(halves, & &1.manifestation_id),
            select: {{e.res_id, e.unit}, e.magnitude}
        )
      )

    each(halves, fn %{manifestation_id: id} ->
      for(unit <- @units, amount = extents[{id, unit}], do: {unit, amount})
      |> worded()
      |> Enum.map(&extent/1)
      |> joined(" · ")
    end)
  end

  defp worded(measured) do
    if List.keymember?(measured, :word, 0),
      do: List.keydelete(measured, :character, 0),
      else: measured
  end

  defp extent({:millisecond, amount}), do: Medium.clock(amount)
  defp extent({:page, amount}), do: Figures.counted(amount, "page", "pages")
  defp extent({:word, amount}), do: Figures.counted(amount, "word", "words")
  defp extent({:character, amount}), do: Figures.counted(amount, "character", "characters")

  defp files(halves) do
    ids = Enum.map(halves, & &1.id)

    found =
      Repo.all(
        from a in Acquisition,
          join: d in DigitalItem,
          on: d.id == a.digital_item_id,
          where: a.state == :placed and (d.id in ^ids or d.manifestation_id in ^ids),
          order_by: [a.inbox_path, a.id],
          select: {d.id, d.manifestation_id, a}
      )

    each(halves, fn %{id: id} ->
      for {item, manifestation, file} <- found, id in [item, manifestation], do: file
    end)
  end

  defp formats(files) do
    said_of_files(files, fn files ->
      for %{format: format} when is_binary(format) <- files, do: Ingest.format_name(format)
    end)
  end

  defp spoken(files, kind) do
    said_of_files(files, fn files ->
      for file <- files,
          %{"kind" => ^kind, "language" => language} when is_binary(language) <-
            List.wrap(file.streams),
          do: Languages.name(language)
    end)
  end

  defp folders(files) do
    said_of_files(files, fn files ->
      for file <- files, do: HeldTwice.folder(file.root, file.inbox_directory)
    end)
  end

  defp names(files) do
    said_of_files(files, fn files ->
      if length(files) > @files_named,
        do: [Figures.counted(length(files), "file", "files")],
        else: Enum.map(files, &named/1)
    end)
  end

  defp named(%Acquisition{missing_since: nil} = file), do: Path.basename(file.inbox_path)
  defp named(%Acquisition{} = file), do: "#{Path.basename(file.inbox_path)} · Missing"

  defp said_of_files(files, said),
    do: Map.new(files, fn {half, files} -> {half, files |> said.() |> joined(", ")} end)

  defp sizes(files) do
    Map.new(files, fn {half, files} ->
      {half, added(for(%{size: size} when is_integer(size) <- files, do: size))}
    end)
  end

  defp added([]), do: nil
  defp added(sizes), do: sizes |> Enum.sum() |> Words.size()

  defp joined(values, between) do
    case values |> Enum.reject(&is_nil/1) |> Enum.uniq() do
      [] -> nil
      stated -> Enum.join(stated, between)
    end
  end
end
