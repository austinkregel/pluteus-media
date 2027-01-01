defmodule PluteusWeb.HeldTwice do
  @moduledoc "How a place where files are held more than once is said, and what deciding it does."

  alias Pluteus.Dedup.Sets
  alias Pluteus.Lifecycle
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Words

  @typedoc "A side as it is called: what tells it from the others, a short form, and its folder or file where that is not its label."
  @type called :: %{
          key: String.t(),
          label: String.t(),
          short: String.t(),
          beneath: String.t() | nil
        }

  @file_nouns {"file", "files"}

  @doc "What a place is called."
  @spec title(map()) :: String.t()
  def title(%{sides: sides, name: name}) do
    case sides |> Enum.map(&{&1.whole, &1.season}) |> Enum.uniq() do
      [{whole, season}] when is_binary(whole) and is_integer(season) ->
        "#{name}, Season #{season}"

      _several ->
        name
    end
  end

  @doc "What each side of a place is called."
  @spec sides(map()) :: [called()]
  def sides(%{sides: sides} = place) do
    called =
      for {side, index} <- Enum.with_index(sides, 1), do: {side, called(side, index, place)}

    shared =
      for {label, count} <- Enum.frequencies_by(called, &elem(&1, 1).label), count > 1, do: label

    for {side, %{label: label} = called} <- called do
      if label in shared and is_nil(called.beneath),
        do: Map.put(called, :label, "#{label} · #{lying_in(side, place)}"),
        else: called
    end
    |> Enum.map(&Map.put_new(&1, :short, &1.label))
  end

  defp called(%{kind: :whole} = side, _index, %{sides: sides}) do
    label =
      case sides |> Enum.map(& &1.whole) |> Enum.uniq() do
        [_one] -> seasoned(side.season)
        _several when is_integer(side.season) -> "#{side.name}, #{seasoned(side.season)}"
        _several -> side.name
      end

    %{key: side.key, label: label, beneath: nil}
  end

  defp called(side, index, place) do
    at = at(side, index, place)

    if place.sets == 1 and differ?(place),
      do: %{key: side.key, label: first_copy(side, place).name, beneath: at.label},
      else: Map.merge(at, %{key: side.key, beneath: nil})
  end

  defp at(%{kind: :folder} = side, _index, _place) do
    label = folder(side.root, side.directory)
    %{label: label, short: Path.basename(label)}
  end

  defp at(%{kind: :copy} = side, index, %{sets: 1} = place),
    do: %{label: first_copy(side, place).file || "File #{index}"}

  defp at(%{kind: :copy}, index, _place), do: %{label: "File #{index}"}

  defp differ?(%{sides: sides} = place) do
    names = Enum.map(sides, &first_copy(&1, place).name)
    Enum.uniq(names) == names
  end

  defp first_copy(%{key: key}, %{rows: [%{copies: copies} | _rest]}),
    do: Enum.find(copies, &(&1.side == key))

  defp lying_in(side, place) do
    %{root: root, directory: directory} = first_copy(side, place)
    folder(root, directory)
  end

  defp seasoned(nil), do: "No season"
  defp seasoned(season), do: "Season #{season}"

  @doc "A folder as it is said: its library root, or the inbox, and where it is beneath."
  @spec folder(String.t() | nil, String.t() | nil) :: String.t()
  def folder(nil, nil), do: "No folder"
  def folder(nil, directory), do: folder("Inbox", directory)
  def folder(root, directory) when directory in [nil, "."], do: root
  def folder(root, directory), do: "#{root}/#{directory}"

  @doc "The side whose names are least often those of its files, the first where several are."
  @spec named_best(map()) :: String.t()
  def named_best(%{sides: sides, rows: rows}) do
    named =
      for row <- rows, copy <- row.copies, named?(copy), reduce: %{} do
        counts -> Map.update(counts, copy.side, 1, &(&1 + 1))
      end

    Enum.max_by(sides, &Map.get(named, &1.key, 0)).key
  end

  defp named?(%{file: nil}), do: true
  defp named?(%{file: file, name: name}), do: name not in [file, Path.rootname(file)]

  @doc "The word for one of what a place holds, and for several."
  @spec nouns(map()) :: {String.t(), String.t()}
  def nouns(%{sides: sides, rows: rows}) do
    members = member_nouns(sides)

    case for(row <- rows, copy <- row.copies, uniq: true, do: noun(copy, members)) do
      [nouns] -> nouns
      _several -> @file_nouns
    end
  end

  defp member_nouns(sides) do
    Map.new(sides, fn side ->
      if side.category in Surfaces.drawn_categories() do
        %{member: one, members: several} = Surfaces.category_icon(side.category)
        {side.key, one && {one, several}}
      else
        {side.key, nil}
      end
    end)
  end

  defp noun(copy, members) do
    cond do
      copy.category not in Surfaces.drawn_categories() -> @file_nouns
      copy.number && members[copy.side] -> members[copy.side]
      true -> own_nouns(Surfaces.category_icon(copy.category))
    end
  end

  defp own_nouns(%{one: one, counted: counted}), do: {Words.lowercased(one), counted}

  @doc "How many files a place holds, and how often each."
  @spec held(map()) :: String.t()
  def held(%{rows: rows, sets: sets, copies: copies, different: different} = place) do
    files = Figures.counted(sets, "file", "files")

    case {rows |> Enum.map(&length(&1.copies)) |> Enum.uniq(), different} do
      {[each], ^sets} -> "#{files}, #{each(sets)}held as #{Words.number(each)} #{several(place)}"
      {[each], _some} -> "#{files}, #{each(sets)}held #{times(each)}"
      {_unlike, _some} -> "#{files}, held as #{Words.figures(copies)} copies"
    end
  end

  defp each(1), do: ""
  defp each(_several), do: "each "

  defp times(2), do: "twice"
  defp times(count), do: "#{Words.number(count)} times"

  defp several(place), do: place |> nouns() |> elem(1)

  @doc "That a place's copies are catalogued as different things, or nil where none is."
  @spec different(map()) :: String.t() | nil
  def different(%{different: 0}), do: nil
  def different(%{different: all, sets: all} = place), do: "Different #{several(place)}"

  def different(%{different: some, sets: all}),
    do: "#{Words.figures(some)} of #{Words.figures(all)} different"

  @doc "How many of what a place holds."
  @spec counted(map(), non_neg_integer()) :: String.t()
  def counted(place, count) do
    {one, several} = nouns(place)
    Figures.counted(count, one, several)
  end

  @doc "What deciding keeps of the files."
  @spec kept(map()) :: String.t()
  def kept(%{rows: rows} = place) do
    {one, _several} = nouns(place)
    files = if Enum.all?(rows, &match?([_, _], &1.copies)), do: "Both files", else: "Every file"
    verb = if files == "Both files", do: "stay", else: "stays"

    "#{files} #{verb} in the library, as copies of one #{one}."
  end

  @doc "Numbers as a short list, three or more in a row as a range."
  @spec numbers([non_neg_integer(), ...]) :: String.t()
  def numbers(numbers) do
    numbers
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.chunk_while([], &run/2, &{:cont, Enum.reverse(&1), []})
    |> Enum.flat_map(&run_said/1)
    |> Words.listed()
  end

  defp run(number, [last | _rest] = run) when number == last + 1, do: {:cont, [number | run]}
  defp run(number, []), do: {:cont, [number]}
  defp run(number, run), do: {:cont, Enum.reverse(run), [number]}

  defp run_said([_, _, _ | _] = run), do: ["#{hd(run)}–#{List.last(run)}"]
  defp run_said(run), do: Enum.map(run, &to_string/1)

  @doc "What a planned decision sends to the recycle bin, and what it leaves apart."
  @spec going(map(), Sets.outcome()) :: String.t()
  def going(place, outcome) do
    [binned(place, outcome.going), apart(outcome.sets)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp binned(_place, []), do: "Nothing goes to the recycle bin."

  defp binned(place, going) do
    gone = MapSet.new(going, & &1.id)
    members = member_nouns(place.sides)

    leaving =
      for(row <- place.rows, copy <- row.copies, gone?(copy, gone), do: copy)
      |> Enum.uniq_by(& &1.manifestation_id)
      |> Enum.group_by(& &1.side)

    phrases =
      for {side, called} <- Enum.zip(place.sides, sides(place)),
          copies = leaving[side.key],
          do: leaving_said(copies, side, called, members)

    {said, one?} =
      case phrases do
        [] -> {Figures.counted(length(going), "record", "records"), match?([_only], going)}
        [_ | _] -> {phrases |> Words.listed() |> Words.capitalized(), one?(leaving)}
      end

    "#{said} #{if one?, do: "goes", else: "go"} to the recycle bin for #{Lifecycle.window_days()} days."
  end

  defp gone?(copy, gone), do: copy.manifestation_id in gone or copy.work_id in gone

  defp one?(leaving), do: match?([[_only]], Map.values(leaving))

  defp leaving_said(copies, side, called, members) do
    grouped = Enum.group_by(copies, &noun(&1, members))
    mixed? = map_size(grouped) > 1

    phrases =
      grouped
      |> Enum.sort_by(fn {nouns, _copies} -> {nouns == @file_nouns, nouns} end)
      |> Enum.flat_map(fn {nouns, copies} -> each_said(nouns, copies, mixed?) end)

    "#{Words.listed(phrases)} of #{of(side, called)}"
  end

  defp each_said(@file_nouns, copies, true),
    do: [Figures.counted(length(copies), "other file", "other files")]

  defp each_said(nouns, copies, _mixed?) do
    case {Enum.all?(copies, & &1.number), copies} do
      {true, _numbered} -> numbered_said(nouns, copies)
      {false, [%{name: name}]} -> [Words.isolated(name)]
      {false, _several} -> [Figures.counted(length(copies), elem(nouns, 0), elem(nouns, 1))]
    end
  end

  defp numbered_said(nouns, copies) do
    discs = copies |> Enum.group_by(& &1.disc, & &1.number) |> Enum.sort()

    several? = match?([_, _ | _], discs)

    for {disc, numbers} <- discs do
      said = "#{noun_for(nouns, numbers)} #{numbers(numbers)}"
      if several? and disc, do: "#{said} of disc #{disc}", else: said
    end
  end

  defp noun_for({one, _several}, [_only]), do: one
  defp noun_for({_one, several}, _numbers), do: several

  defp of(%{kind: :whole, season: season}, %{label: "Season " <> _} = called)
       when is_integer(season),
       do: called.label

  defp of(%{kind: :copy}, %{beneath: nil, label: "File " <> _ = label}), do: label
  defp of(_side, called), do: Words.isolated(called.beneath || called.label)

  defp apart(sets) do
    case Enum.sum_by(sets, &length(&1.apart)) do
      0 -> nil
      1 -> "1 copy stays apart."
      count -> "#{Words.figures(count)} copies stay apart."
    end
  end

  @doc "Why a place was not decided, or cannot be."
  @spec refused(Sets.refusal(), map()) :: String.t()
  def refused(:no_sets, _place), do: "None selected"
  def refused(:no_such_side, _place), do: "Changed meanwhile"

  def refused({:changed_meanwhile, sets}, _place),
    do: "#{Words.figures(length(sets))} changed meanwhile"

  def refused({_pair, {res, :already_recycled}}, place),
    do: "#{named(place, res)} · in the recycle bin"

  def refused({_pair, {res, gone}}, place) when gone in [:purged, :no_such_res],
    do: "#{named(place, res)} · deleted"

  def refused({_pair, reason}, _place)
      when reason in [:kept_embodies_several_expressions, :other_embodies_several_expressions],
      do: "Several versions in one file"

  def refused({_pair, reason}, _place)
      when reason in [:kept_embodies_no_expression, :other_embodies_no_expression],
      do: "File with no version"

  defp named(%{rows: rows}, res) do
    found =
      for(row <- rows, copy <- row.copies, do: copy)
      |> Enum.find(&(res in [&1.manifestation_id, &1.work_id, &1.id]))

    if found, do: Words.isolated(found.name), else: "One file"
  end

  @doc "What a decision did."
  @spec done(map(), Sets.choice(), Sets.outcome()) :: String.t()
  def done(place, choice, outcome) do
    "#{Words.isolated(title(place))} · #{counted(place, length(outcome.sets))} " <>
      done_as(place, choice)
  end

  defp done_as(_place, :apart), do: "kept apart"
  defp done_as(%{different: 0}, {:keep, _side}), do: "joined"

  defp done_as(place, {:keep, key}), do: "kept as #{kept_as(place, key)}"

  @doc "The short name of the side kept."
  @spec kept_as(map(), String.t()) :: String.t()
  def kept_as(place, key),
    do: Words.isolated((place |> sides() |> Enum.find(&(&1.key == key))).short)

  @doc "Where a copy's file lies, or nil where it was never a file of a folder."
  @spec path(map()) :: String.t() | nil
  def path(%{file: nil}), do: nil

  def path(%{root: root, directory: directory, file: file}),
    do: "#{folder(root, directory)}/#{file}"
end
