defmodule Pluteus.Ingest.Sidecar do
  @moduledoc """
  What a metadata document beside a holding states about it (spec-04 §6.3, §4.6).

  §6.3 names a companion `.nfo` among the evidence a category is decided from, and for a
  great deal of what a household holds it is the only thing that says what a file is: a
  television rip states nothing in its own container — no title, no show, no number — and
  the document a media manager wrote beside it states all three.

  **The root element says what the document is about**, which is already how §4.6 tells a
  media manager's `.nfo` from a release's notes. The registry holds that vocabulary and
  what each root describes; a root it does not name states nothing, rather than being read
  as whatever it resembles.

  **Scope follows the rule §4.6 links a companion by.** A document named after a media
  file describes that file; any other describes what the directory holds. So a document's
  evidence reaches exactly what its link reaches, and the two cannot disagree about which
  holding they are about. One kind reaches further: a document that names the files it is
  about by path speaks for every directory beneath its own, and only for a file it names.

  **Read where the file lies**: in the inbox, which §4.3 moves a file out of once the
  deployment takes it, so what it is has to be known before that; or in a library root
  (§4.8), where it stays. The directory is also where the relationship between a document
  and what it describes is plainest, since it is the arrangement a person, or the tool
  maintaining the root, made. Each function takes the inbox's path or the
  `Pluteus.Library.Root` the file is in, and the two are not interchangeable: only the
  inbox has documents the deployment has already taken elsewhere.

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

  A document naming the file outranks one naming the directory, because the nearer
  statement about a thing is the one to believe.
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

  What `evidence/2` merges under the registry's names is read here as the document says
  it: a match file's fields are the show's, and a reader that needs to know a value is
  the show's rather than the holding's own asks the document rather than the merge.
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

  # The nearer statement about a thing is the one to believe, so a document named after
  # the file is read before one that names the directory, and what the nearer one says is
  # what survives the merge.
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

  # A document in the inbox may already have been taken. A pass walks a directory in
  # order and a companion is decided by what it is, so the document beside a holding is
  # often the deployment's before the holding is examined; what it states does not stop
  # being true when its bytes move, so it is read where it now lies. The inbox copy
  # answers where both exist, since that is the one a person has been editing.
  #
  # A document in a library root is never taken anywhere, so it is always read where it
  # lies, and a document taken from the inbox's directory of the same relative name says
  # nothing about a file in a root.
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
  # A document that cannot be read is not an error here — §6.3 is deciding a category from
  # whatever evidence there is, and a document nobody can parse is evidence of nothing.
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

  # Only the fields the rule names, under the names the rest of the registry uses: a
  # match file's `Title` is the show's and never the episode's.
  defp renamed(fields, as) do
    for {from, to} <- as, value = fields[from], into: %{}, do: {to, value}
  end

  defp numbered(%{season: season, episode: nil}), do: %{"season" => to_string(season)}

  defp numbered(%{season: season, episode: episode}),
    do: %{"season" => to_string(season), "episode" => to_string(episode)}

  # The fields are read before the rule is asked what the document decides, because a
  # root a format writes for more than one kind of thing says which by what it carries.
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

  # A document about the file itself says what that file is. One about what the file
  # belongs to does not: an album document dates the release and never makes a track an
  # album.
  #
  # A document naming no file in particular says what a holding is only where the
  # directory holds one, which is the same condition §4.6 links an unnamed companion
  # under: among several it names none of them, and taking one would be a guess about
  # which.
  defp categorizes(%{describes: :whole}, _scope, _base, _directory), do: nil

  defp categorizes(%{describes: :holding, category: category}, :file, _base, _directory),
    do: category

  defp categorizes(%{describes: :holding, category: category}, :directory, base, directory),
    do: if(alone?(base, directory), do: category)

  # One file in the directory is a thing a document could be about. The rest are the
  # documents, the covers and the notes, which describe rather than are described.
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
