defmodule Pluteus.Ingest.Sidecar do
  @moduledoc "What a metadata document beside a holding states about it."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Document
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Plexmatch
  alias Pluteus.Ingest.Registry
  alias Pluteus.Library
  alias Pluteus.Library.Surroundings
  alias Pluteus.Lifecycle
  alias Pluteus.Repo
  alias Pluteus.Storage
  alias Pluteus.Storage.Direct

  @typedoc "What the documents beside a holding state."
  @type evidence :: %{category: String.t() | nil, fields: %{String.t() => String.t()}}

  @typedoc "Where a file lies: the inbox's path, or the library root it is in."
  @type lying_in :: Path.t() | Library.Root.t()

  @doc "What the documents around a file in the inbox or a library root state about it."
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

  @typedoc "A match file naming a file: its own fields, and the member that names the file."
  @type naming :: %{fields: %{String.t() => String.t()}, member: map()}

  @doc "Every match file above a file that names it, nearest first."
  @spec match_files(lying_in(), String.t()) :: [naming()]
  def match_files(lying_in, relative) do
    for {directory, name, at} <-
          lying_in |> documents(relative) |> Enum.sort_by(&depth/1, :desc),
        Registry.members_named_by(name) != nil,
        read = Plexmatch.read(leading(at)),
        member = Plexmatch.member_at(read, Path.relative_to(relative, directory)),
        do: %{fields: read.fields, member: member}
  end

  @doc "The show the nearest match file above a file names, or nil."
  @spec show_above(lying_in(), String.t()) :: String.t() | nil
  def show_above(lying_in, relative) do
    lying_in
    |> documents(relative)
    |> Enum.sort_by(&depth/1, :desc)
    |> Enum.find_value(fn {_directory, name, at} ->
      if Registry.members_named_by(name), do: Plexmatch.read(leading(at)).fields["title"]
    end)
  end

  defp base(%Library.Root{path: path}), do: path
  defp base(inbox) when is_binary(inbox), do: inbox

  defp depth({".", _name, _at}), do: 0
  defp depth({directory, _name, _at}), do: length(Path.split(directory))

  defp nearness(%{scope: :file}), do: 0
  defp nearness(%{scope: :directory}), do: 1

  defp documents(lying_in, relative) do
    directories = above(Path.dirname(relative))
    here = Enum.flat_map(directories, &documents_in(lying_in, &1))

    here ++ taken(lying_in, directories, here)
  end

  defp documents_in(lying_in, directory) do
    Surroundings.once(lying_in, {:documents, directory}, fn ->
      at = Path.join(base(lying_in), directory)

      for name <- entries(at),
          metadata?(Path.join(at, name)),
          do: {directory, name, Path.join([base(lying_in), directory, name])}
    end)
  end

  defp taken(%Library.Root{}, _directories, _here), do: []

  defp taken(inbox, directories, in_inbox) when is_binary(inbox) do
    for taken <- taken_from(directories),
        not Enum.any?(in_inbox, fn {_at, name, _path} ->
          name == Path.basename(taken.inbox_path)
        end),
        do: {taken.inbox_directory, Path.basename(taken.inbox_path), Storage.path(taken.location)}
  end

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

  defp above("."), do: ["."]
  defp above(directory), do: ["." | directory |> Path.split() |> Enum.scan(&Path.join(&2, &1))]

  defp entries(directory) do
    case File.ls(directory) do
      {:ok, names} -> Enum.sort(names)
      {:error, :enoent} -> []
      {:error, reason} -> raise File.Error, reason: reason, action: "list", path: directory
    end
  end

  defp metadata?(path) do
    Direct.regular?(path) and
      Registry.companion_kind(Path.basename(path), fn -> leading(path) end) == "metadata"
  end

  defp leading(path), do: Storage.leading_file(path, Registry.sidecar_ceiling())

  defp stated(lying_in, directory, name, at, relative) do
    bytes = Surroundings.once(lying_in, {:document, at}, fn -> leading(at) end)

    case Registry.members_named_by(name) do
      nil -> as_markup(lying_in, directory, name, relative, bytes)
      rule -> as_member(directory, relative, bytes, rule)
    end
  end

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

  defp describes?(:whole, _scope, _lying_in, _directory), do: true
  defp describes?(:holding, :file, _lying_in, _directory), do: true
  defp describes?(:holding, :directory, lying_in, directory), do: alone?(lying_in, directory)

  defp read_as(root, scope, fields) do
    rule = Registry.sidecar_document(root, fields)

    %{scope: scope, category: rule.category, fields: named_as(fields, rule.fields_as)}
  end

  defp named_as(fields, as),
    do: Map.new(fields, fn {name, value} -> {as[name] || name, value} end)

  defp unreadable(document, refusal),
    do: {"document_beside_unreadable", Map.put(FindingWords.cause(refusal), "document", document)}

  defp alone?(lying_in, directory),
    do:
      Surroundings.once(lying_in, {:alone, directory}, fn -> lies_alone?(lying_in, directory) end)

  defp lies_alone?(lying_in, directory) do
    at = Path.join(base(lying_in), directory)

    lying =
      at
      |> entries()
      |> Enum.filter(&(Direct.regular?(Path.join(at, &1)) and not companion?(at, &1)))

    1 ==
      lying
      |> Enum.concat(taken_media(lying_in, directory))
      |> Enum.uniq()
      |> without_notes()
      |> length()
  end

  defp without_notes(names) do
    if Enum.any?(names, &Registry.video_name?/1),
      do: Enum.reject(names, &Registry.note_name?/1),
      else: names
  end

  @doc "Whether a video lies in a file's directory, or below it where that is not the inbox's or the root's own."
  @spec with_a_video?(lying_in(), String.t()) :: boolean()
  def with_a_video?(lying_in, relative) do
    directory = Path.dirname(relative)

    Surroundings.once(lying_in, {:video, directory}, fn ->
      video_in?(Path.join(base(lying_in), directory), directory != ".")
    end) or video_taken?(lying_in, directory)
  end

  defp video_in?(at, below?) do
    names = entries(at)

    Enum.any?(names, &(Registry.video_name?(&1) and Direct.regular?(Path.join(at, &1)))) or
      (below? and
         Enum.any?(names, &(directory?(Path.join(at, &1)) and video_in?(Path.join(at, &1), true))))
  end

  defp directory?(path), do: match?({:ok, %File.Stat{type: :directory}}, Direct.lstat(path))

  defp video_taken?(%Library.Root{}, _directory), do: false

  defp video_taken?(inbox, directory) when is_binary(inbox) do
    taken =
      from a in Acquisition,
        where: is_nil(a.root) and a.media_class == :video,
        where: not is_nil(a.inbox_released_at) and a.state != :vanished

    Repo.exists?(
      if directory == ".",
        do: from(a in taken, where: a.inbox_directory == "."),
        else:
          from(a in taken,
            where:
              a.inbox_directory == ^directory or
                fragment("starts_with(?, ?)", a.inbox_directory, ^(directory <> "/"))
          )
    )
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
