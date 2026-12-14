defmodule Pluteus.Ingest.Sidecar do
  @moduledoc """
  What a metadata document beside a holding states about it (spec-04 §6.3, §4.6).

  §6.3 names a companion `.nfo` among the evidence a category is decided from, and for a
  great deal of what a household holds it is the only thing that says what a file is: a
  television rip states nothing in its own container — no title, no show, no number — and
  the document a media manager wrote beside it states all three.

  The root element says what the document is about, and the registry holds what each root
  describes. A root the registry does not name states nothing.

  A document named after a media file describes that file. Any other describes the
  directory it is in. A document that names files by path describes those files, beneath
  its own directory.

  Documents are read where they lie: in the inbox, from which §4.3 moves files once taken,
  or in a library root (§4.8). Each function takes the inbox's path or the
  `Pluteus.Library.Root` the file is in. Only the inbox holds documents already taken
  elsewhere.

  The document is from the inbox or a root, so it is hostile input:
  `Pluteus.Ingest.Document` reads it under spec-04 §11's bounds and nothing here parses
  markup itself.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Document
  alias Pluteus.Ingest.Plexmatch
  alias Pluteus.Ingest.Registry
  alias Pluteus.Library
  alias Pluteus.Repo
  alias Pluteus.Storage

  @typedoc """
  What the documents beside a holding state: the category one of them says it is, and
  the fields all of them carry, under the names they were written with.
  """
  @type evidence :: %{category: String.t() | nil, fields: %{String.t() => String.t()}}

  @typedoc """
  Where a file lies: the inbox's path, or the library root it is in.
  """
  @type lying_in :: Path.t() | Library.Root.t()

  @doc """
  What the documents around a file in the inbox or a library root state about it.

  A document naming the file takes precedence over one naming the directory.
  """
  @spec evidence(lying_in(), String.t()) :: evidence()
  def evidence(lying_in, relative) do
    base = base(lying_in)

    read =
      lying_in
      |> documents(relative)
      |> Enum.map(fn {directory, name, at} -> stated(base, directory, name, at, relative) end)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(&nearness/1)

    %{
      category: Enum.find_value(read, & &1.category),
      fields: Enum.reduce(read, %{}, fn one, carried -> Map.merge(one.fields, carried) end)
    }
  end

  @typedoc """
  A match file naming a file: its own fields as it writes them, by lowercase name, and
  the member that names the file.
  """
  @type naming :: %{fields: %{String.t() => String.t()}, member: map()}

  @doc """
  Every match file above a file in the inbox or a library root that names it, with the
  fields it states as it writes them and the member naming the file
  (`Pluteus.Ingest.Plexmatch`), nearest first.

  Fields are returned as the document writes them. A match file's fields are the show's.
  """
  @spec match_files(lying_in(), String.t()) :: [naming()]
  def match_files(lying_in, relative) do
    for {directory, name, at} <-
          lying_in |> documents(relative) |> Enum.sort_by(&depth/1, :desc),
        Registry.members_named_by(name) != nil,
        read = Plexmatch.read(leading(at)),
        member = Plexmatch.member_at(read, Path.relative_to(relative, directory)),
        do: %{fields: read.fields, member: member}
  end

  defp base(%Library.Root{path: path}), do: path
  defp base(inbox) when is_binary(inbox), do: inbox

  # How far beneath the inbox or the root a document's directory is.
  defp depth({".", _name, _at}), do: 0
  defp depth({directory, _name, _at}), do: length(Path.split(directory))

  # Sorted so that a document naming the file is read first, and its fields win the merge.
  defp nearness(%{scope: :file}), do: 0
  defp nearness(%{scope: :directory}), do: 1

  # Every metadata document in the file's own directory, and every one above it: the
  # latter speak only where they name the file, which `stated/5` decides.
  defp documents(lying_in, relative) do
    directories = above(Path.dirname(relative))
    base = base(lying_in)

    here =
      for directory <- directories,
          name <- entries(Path.join(base, directory)),
          metadata?(Path.join([base, directory, name])),
          do: {directory, name, Path.join([base, directory, name])}

    here ++ taken(lying_in, directories, here)
  end

  # A document in the inbox may already have been taken, and is read where it now lies. Where
  # both exist, the inbox copy is read.
  #
  # A document in a library root is never taken, and is read where it lies. Documents taken
  # from the inbox are not read for a file in a root.
  defp taken(%Library.Root{}, _directories, _here), do: []

  defp taken(inbox, directories, in_inbox) when is_binary(inbox) do
    for taken <- taken_from(directories),
        not Enum.any?(in_inbox, fn {_at, name, _path} ->
          name == Path.basename(taken.inbox_path)
        end),
        do: {taken.inbox_directory, Path.basename(taken.inbox_path), Storage.path(taken.location)}
  end

  defp taken_from(directories) do
    Repo.all(
      from a in Acquisition,
        where: is_nil(a.root),
        where: a.inbox_directory in ^directories,
        where: a.companion_kind == "metadata",
        where: not is_nil(a.inbox_released_at),
        order_by: a.id
    )
  end

  # The file's own directory and every directory it sits under, inside the inbox or root.
  defp above("."), do: ["."]
  defp above(directory), do: ["." | directory |> Path.split() |> Enum.scan(&Path.join(&2, &1))]

  defp entries(directory) do
    case File.ls(directory) do
      {:ok, names} -> Enum.sort(names)
      {:error, _unreadable} -> []
    end
  end

  defp metadata?(path) do
    File.regular?(path) and
      Registry.companion_kind(Path.basename(path), fn -> leading(path) end) == "metadata"
  end

  defp leading(path), do: Storage.leading_file(path, Registry.sidecar_ceiling())

  # What one document states about this file, or nil where it states nothing: a root the
  # registry does not name, bytes that are not markup, a document that could not be read
  # at all, or one above the file that does not name it.
  #
  # A document that cannot be read states nothing, and no error is raised for it.
  defp stated(base, directory, name, at, relative) do
    bytes = leading(at)

    case Registry.members_named_by(name) do
      nil -> as_markup(base, directory, name, relative, bytes)
      rule -> as_member(directory, relative, bytes, rule)
    end
  end

  # A document that names the files it is about by path states what it states only about
  # a file it names, wherever that file sits beneath it.
  defp as_member(directory, relative, bytes, rule) do
    read = Plexmatch.read(bytes)

    case Plexmatch.member_at(read, Path.relative_to(relative, directory)) do
      nil ->
        nil

      member ->
        %{
          scope: :file,
          category: rule.category,
          fields: read.fields |> renamed(rule.fields_as) |> Map.merge(numbered(member))
        }
    end
  end

  # Only the fields the rule names, under the names the rest of the registry uses.
  defp renamed(fields, as) do
    for {from, to} <- as, value = fields[from], into: %{}, do: {to, value}
  end

  defp numbered(%{season: season, episode: nil}), do: %{"season" => to_string(season)}

  defp numbered(%{season: season, episode: episode}),
    do: %{"season" => to_string(season), "episode" => to_string(episode)}

  # The fields are read first, since the rule may decide on them.
  defp as_markup(base, directory, name, relative, bytes) do
    with true <- directory == Path.dirname(relative),
         {:ok, fields} <- Document.fields(bytes),
         rule when not is_nil(rule) <-
           Registry.sidecar_document(Registry.document_root(bytes), fields) do
      scope = scope(name, relative)

      %{scope: scope, category: categorizes(rule, scope, base, directory), fields: fields}
    else
      _states_nothing -> nil
    end
  end

  # A document about the file itself states what the file is. A document about what the file
  # belongs to states no category.
  #
  # A document naming no file in particular states what a holding is only where the
  # directory holds one file that is not a companion (§4.6).
  defp categorizes(%{describes: :whole}, _scope, _base, _directory), do: nil

  defp categorizes(%{describes: :holding, category: category}, :file, _base, _directory),
    do: category

  defp categorizes(%{describes: :holding, category: category}, :directory, base, directory),
    do: if(alone?(base, directory), do: category)

  # Counts the regular files in the directory that are not companions.
  defp alone?(base, directory) do
    at = Path.join(base, directory)

    1 ==
      at
      |> entries()
      |> Enum.filter(&File.regular?(Path.join(at, &1)))
      |> Enum.count(&(Registry.companion_kind(&1, fn -> leading(Path.join(at, &1)) end) == nil))
  end

  defp scope(name, relative) do
    if base_name(name) == base_name(relative), do: :file, else: :directory
  end

  defp base_name(path),
    do: path |> Path.basename() |> Path.rootname() |> String.downcase()
end
