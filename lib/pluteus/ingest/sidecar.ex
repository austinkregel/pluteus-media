defmodule Pluteus.Ingest.Sidecar do
  @moduledoc """
  What a metadata document beside a holding states about it (spec-04 §6.3, §4.6).

  The root element says what the document is about, and the registry holds what each root
  describes. A root the registry does not name states nothing.

  A document about a holding describes the file it is named after, or the only file in its
  directory that is not a companion. A document about an album, a show or an artist
  describes every file in its directory. A document that names files by path describes
  those files, beneath its own directory.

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
  alias Pluteus.Lifecycle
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

  A document naming the file takes precedence over one naming the directory. A document
  describing the file that cannot be read answers an error naming it, as the kind and the
  detail of a finding.
  """
  @spec evidence(lying_in(), String.t()) :: {:ok, evidence()} | {:error, {String.t(), map()}}
  def evidence(lying_in, relative) do
    stated =
      lying_in
      |> documents(relative)
      |> Enum.map(fn {directory, name, at} -> stated(lying_in, directory, name, at, relative) end)
      |> Enum.reject(&is_nil/1)

    case Enum.find(stated, &match?({:error, _unreadable}, &1)) do
      nil -> {:ok, stated |> Enum.map(&elem(&1, 1)) |> merged()}
      unreadable -> unreadable
    end
  end

  defp merged(stated) do
    read = Enum.sort_by(stated, &nearness/1)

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

  # A document placed and since recycled or purged is not held, and says nothing.
  defp taken_from(directories) do
    taken =
      Repo.all(
        from a in Acquisition,
          where: is_nil(a.root),
          where: a.inbox_directory in ^directories,
          where: a.companion_kind == "metadata",
          where: not is_nil(a.inbox_released_at),
          order_by: a.id
      )

    live =
      taken |> Enum.map(& &1.digital_item_id) |> Enum.reject(&is_nil/1) |> Lifecycle.live_among()

    Enum.filter(taken, &(&1.state != :placed or MapSet.member?(live, &1.digital_item_id)))
  end

  # The file's own directory and every directory it sits under, inside the inbox or root.
  defp above("."), do: ["."]
  defp above(directory), do: ["." | directory |> Path.split() |> Enum.scan(&Path.join(&2, &1))]

  # A directory of the inbox is removed once the last file in it is taken.
  defp entries(directory) do
    case File.ls(directory) do
      {:ok, names} -> Enum.sort(names)
      {:error, :enoent} -> []
      {:error, reason} -> raise File.Error, reason: reason, action: "list", path: directory
    end
  end

  defp metadata?(path) do
    File.regular?(path) and
      Registry.companion_kind(Path.basename(path), fn -> leading(path) end) == "metadata"
  end

  defp leading(path), do: Storage.leading_file(path, Registry.sidecar_ceiling())

  # What one document states about this file, or nil where it states nothing: a root the
  # registry does not name, bytes that are not markup, or a document about another file.
  defp stated(lying_in, directory, name, at, relative) do
    bytes = leading(at)

    case Registry.members_named_by(name) do
      nil -> as_markup(lying_in, directory, name, relative, bytes)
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
        {:ok,
         %{
           scope: :file,
           category: rule.category,
           fields: read.fields |> renamed(rule.fields_as) |> Map.merge(numbered(member))
         }}
    end
  end

  # Only the fields the rule names, under the names the rest of the registry uses.
  defp renamed(fields, as) do
    for {from, to} <- as, value = fields[from], into: %{}, do: {to, value}
  end

  defp numbered(%{season: season, episode: nil}), do: %{"season" => to_string(season)}

  defp numbered(%{season: season, episode: episode}),
    do: %{"season" => to_string(season), "episode" => to_string(episode)}

  defp as_markup(lying_in, directory, name, relative, bytes) do
    root = Registry.document_root(bytes)
    scope = scope(name, relative)

    with true <- directory == Path.dirname(relative),
         %{describes: describes} <- Registry.sidecar_document(root),
         true <- describes?(describes, scope, lying_in, directory) do
      case Document.fields(bytes) do
        {:ok, fields} -> {:ok, read_as(root, scope, fields)}
        {:error, refusal} -> {:error, unreadable(Path.join(directory, name), refusal)}
      end
    else
      _about_something_else -> nil
    end
  end

  # A document about a holding describes the file it is named after, or the one file its
  # directory holds that is not a companion (§4.6).
  defp describes?(:whole, _scope, _lying_in, _directory), do: true
  defp describes?(:holding, :file, _lying_in, _directory), do: true
  defp describes?(:holding, :directory, lying_in, directory), do: alone?(lying_in, directory)

  defp read_as(root, scope, fields) do
    rule = Registry.sidecar_document(root, fields)

    %{scope: scope, category: rule.category, fields: named_as(fields, rule.fields_as)}
  end

  defp named_as(fields, as),
    do: Map.new(fields, fn {name, value} -> {as[name] || name, value} end)

  defp unreadable(document, refusal) do
    {"document_beside_unreadable",
     %{document: document, reason: refusal |> inspect() |> String.slice(0, 500)}}
  end

  # Counts the files in the directory that are not companions: those lying in it, and for
  # the inbox, those already taken from it.
  defp alone?(lying_in, directory) do
    at = Path.join(base(lying_in), directory)

    lying =
      at
      |> entries()
      |> Enum.filter(&(File.regular?(Path.join(at, &1)) and not companion?(at, &1)))

    1 == lying |> Enum.concat(taken_media(lying_in, directory)) |> Enum.uniq() |> length()
  end

  defp companion?(at, name),
    do: Registry.companion_kind(name, fn -> leading(Path.join(at, name)) end) != nil

  defp taken_media(%Library.Root{}, _directory), do: []

  defp taken_media(inbox, directory) when is_binary(inbox) do
    Repo.all(
      from a in Acquisition,
        where: is_nil(a.root) and a.inbox_directory == ^directory,
        where: not is_nil(a.inbox_released_at) and is_nil(a.companion_kind),
        where: a.state != :vanished,
        select: a.inbox_path
    )
    |> Enum.map(&Path.basename/1)
  end

  defp scope(name, relative) do
    if base_name(name) == base_name(relative), do: :file, else: :directory
  end

  defp base_name(path),
    do: path |> Path.basename() |> Path.rootname() |> String.downcase()
end
