defmodule PluteusWeb.Findings.Groups do
  @moduledoc "How a group of findings is said, where it is shown and the one action it is offered with."

  use PluteusWeb, :verified_routes

  alias Pluteus.Findings.Group
  alias Pluteus.Findings.Registry
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Registry, as: IngestRegistry
  alias Pluteus.Ingest.SaidCover
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Words

  @undecided "category_undecided"
  @numbered_by_name "numbered_only_by_file_name"
  @equated "equated"

  @typedoc "An action done where it is offered, or one a page is opened for."
  @type offered ::
          {:act, :seen | :set_aside | :try_again, String.t()} | {:open, String.t(), String.t()}

  @doc "The kind of finding a file of no decided kind has."
  @spec undecided() :: String.t()
  def undecided, do: @undecided

  @doc "The kind of finding an episode placed only by its file name has."
  @spec numbered_by_name() :: String.t()
  def numbered_by_name, do: @numbered_by_name

  @doc "The kind of finding two things joined automatically have."
  @spec equated() :: String.t()
  def equated, do: @equated

  @doc "What a kind of finding is called."
  @spec title(String.t()) :: String.t()
  def title(kind), do: kind |> FindingWords.kind!() |> Map.fetch!("title")

  @doc "What a group is called."
  @spec name(Group.t()) :: String.t()
  def name(%Group{cause: cause, name: name}) when cause in [:format, :extension],
    do: "#{name} files"

  def name(%Group{name: name}), do: name

  @doc "The kind of a group's findings and where their files are, as far as its name says neither."
  @spec about(Group.t()) :: String.t()
  def about(%Group{} = group) do
    [title(group.kind), spread(group)]
    |> Enum.reject(&(&1 in [nil, name(group)]))
    |> Enum.join(" · ")
  end

  @doc "Where a group's files are, as far as its name does not say it."
  @spec spread(Group.t()) :: String.t() | nil
  def spread(%Group{cause: :series, seasons: seasons}) when seasons > 1,
    do: "#{Figures.count(seasons)} seasons"

  def spread(%Group{cause: :library}), do: nil
  def spread(%Group{cause: :inbox}), do: nil

  def spread(%Group{libraries: [library], folders: folders}) when folders > 1,
    do: "#{Figures.count(folders)} folders in #{Words.isolated(library)}"

  def spread(%Group{} = group), do: library(group)

  @doc "The library a group's files are in, how many they are in, or the inbox."
  @spec library(Group.t()) :: String.t() | nil
  def library(%Group{libraries: [library]}), do: library
  def library(%Group{libraries: [], inbox: true}), do: "Inbox"
  def library(%Group{libraries: []}), do: nil
  def library(%Group{libraries: several}), do: "#{length(several)} libraries"

  @doc "Where a kind's findings are shown."
  @spec kind_address(String.t()) :: String.t()
  def kind_address(kind) do
    if section(kind) == "damaged_recordings",
      do: ~p"/findings/recordings",
      else: ~p"/findings/kinds/#{kind}"
  end

  @doc "Where a group's findings are shown."
  @spec address(Group.t(), keyword()) :: String.t()
  def address(%Group{kind: kind, key: key}, also \\ []) do
    if section(kind) == "damaged_recordings",
      do: ~p"/findings/recordings",
      else: ~p"/findings/kinds/#{kind}?#{[group: key] ++ also}"
  end

  @doc "The section a kind is shown under."
  @spec section(String.t()) :: String.t()
  def section(kind) do
    %{name: name} = Enum.find(Registry.sections(), &is_map_key(&1.kinds, kind))
    name
  end

  @doc "The one action a group is offered with."
  @spec offered(Group.t()) :: offered()
  def offered(%Group{kind: @undecided} = group) do
    case {sayable(group), likely(group)} do
      {[], nil} -> {:act, :set_aside, "Set aside"}
      {_kinds, nil} -> {:open, "Choose a kind", address(group)}
      {_kinds, kind} -> {:open, "Add as #{counted(kind)}", address(group, say: kind)}
    end
  end

  def offered(%Group{kind: @numbered_by_name} = group),
    do: {:open, "Number episodes", address(group)}

  def offered(%Group{kind: @equated}), do: {:act, :seen, "Mark seen"}

  def offered(%Group{kind: kind}) do
    if section(kind) == "not_made",
      do: {:act, :try_again, "Try again"},
      else: {:act, :set_aside, "Set aside"}
  end

  @doc "The kind a group's files most likely are, or nil where nothing says it."
  @spec likely(Group.t()) :: String.t() | nil
  def likely(%Group{cause: :picture_of_a_book}), do: SaidCover.kind()

  def likely(%Group{libraries: [_ | _] = libraries} = group) do
    if "audiobook" in sayable(group) and Enum.all?(libraries, &of_books?/1), do: "audiobook"
  end

  def likely(%Group{}), do: nil

  defp of_books?(library) do
    named = library |> String.downcase() |> String.replace(["-", "_"], " ")

    named in (IngestRegistry.directories_filing("text", "ebook") ++
                IngestRegistry.directories_filing("audio", "audiobook"))
  end

  defp sayable(%Group{cause: cause}) when cause in [:picture_of_a_book, :picture_of_no_book],
    do: IngestRegistry.said_kinds(:image)

  defp sayable(%Group{cause: :format, name: name}) do
    formats = for {format, ^name} <- IngestRegistry.format_names(), do: format

    formats
    |> Enum.map(&IngestRegistry.media_type/1)
    |> Enum.find_value(&media_class/1)
    |> case do
      nil -> []
      class -> IngestRegistry.said_kinds(class)
    end
  end

  defp sayable(%Group{}), do: []

  defp media_class(media_type),
    do: Enum.find([:image, :audio, :video], &String.starts_with?(media_type, "#{&1}/"))

  @doc "What one file of a kind a person can say is called."
  @spec one(String.t()) :: String.t()
  def one(kind), do: if(kind == SaidCover.kind(), do: "Cover", else: icon(kind).one)

  @doc "What several files of a kind a person can say are called."
  @spec counted(String.t()) :: String.t()
  def counted(kind), do: if(kind == SaidCover.kind(), do: "covers", else: icon(kind).counted)

  @doc "A count of files of a kind a person can say."
  @spec counted(String.t(), non_neg_integer()) :: String.t()
  def counted(kind, count),
    do: Figures.counted(count, Words.lowercased(one(kind)), counted(kind))

  defp icon(kind), do: Surfaces.category_icon(kind)
end
