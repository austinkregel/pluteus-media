defmodule Pluteus.Ingest.Registry do
  @moduledoc "The vocabularies ingest decides by."

  @key {__MODULE__, :registry}

  @doc "Whether a path relative to the inbox names something that is never a holding."
  @spec ignored?(String.t()) :: boolean()
  def ignored?(relative_path) do
    %{"names" => names, "prefixes" => prefixes, "suffixes" => suffixes, "directories" => dirs} =
      registry()["inbox_ignore"]

    segments = Path.split(relative_path)
    {directories, [file_name]} = Enum.split(segments, -1)

    Enum.any?(directories, &(&1 in dirs)) or file_name in names or
      String.starts_with?(file_name, prefixes) or String.ends_with?(file_name, suffixes)
  end

  @doc "The companion kind a file name matches, or nil."
  @spec companion_kind(String.t(), (-> binary())) :: String.t() | nil
  def companion_kind(file_name, leading \\ fn -> "" end) do
    file_name = String.downcase(file_name)

    Enum.find_value(registry()["companions"], fn pattern ->
      if names?(pattern, file_name) and rooted?(pattern, leading), do: pattern["kind"]
    end)
  end

  @doc "Every companion kind a pattern can answer with."
  @spec companion_kinds() :: [String.t()]
  def companion_kinds do
    registry()["companions"] |> Enum.map(& &1["kind"]) |> Enum.uniq() |> Enum.sort()
  end

  @doc "The companion kind a plain text file lying with a video is."
  @spec note_kind() :: String.t()
  def note_kind, do: registry()["notes"]["kind"]

  @doc "Whether a format is one a note is written in."
  @spec note_format?(String.t()) :: boolean()
  def note_format?(format), do: format in registry()["notes"]["formats"]

  @doc "Whether a file name is a note's."
  @spec note_name?(String.t()) :: boolean()
  def note_name?(file_name), do: extension(file_name) in registry()["notes"]["extensions"]

  @doc "Whether a file name is a video's."
  @spec video_name?(String.t()) :: boolean()
  def video_name?(file_name), do: extension(file_name) in registry()["video_extensions"]

  @doc "Whether a probed container is a text file read as pictures of its characters."
  @spec text_reader?(String.t() | nil) :: boolean()
  def text_reader?(format_name), do: format_name in registry()["text_readers"]

  @doc "Whether a format is a program's."
  @spec program_format?(String.t()) :: boolean()
  def program_format?(format), do: format in registry()["programs"]["formats"]

  @doc "Whether a file name is a program's."
  @spec program_name?(String.t()) :: boolean()
  def program_name?(file_name), do: extension(file_name) in registry()["programs"]["extensions"]

  @doc "Whether a file name is one a program would pose under."
  @spec posed_name?(String.t()) :: boolean()
  def posed_name?(file_name),
    do: video_name?(file_name) or extension(file_name) in registry()["programs"]["poses_as"]

  defp extension(file_name),
    do: file_name |> Path.extname() |> String.trim_leading(".") |> String.downcase()

  defp names?(pattern, file_name) do
    by_extension?(pattern, file_name) or
      String.ends_with?(file_name, pattern["suffixes"] || []) or
      file_name in (pattern["names"] || [])
  end

  defp by_extension?(pattern, file_name) do
    extension = file_name |> Path.extname() |> String.trim_leading(".")

    extension in (pattern["extensions"] || []) and
      (pattern["base_names"] == nil or Path.rootname(file_name) in pattern["base_names"])
  end

  defp rooted?(%{"roots" => roots}, leading), do: root_element(leading.()) in roots
  defp rooted?(_pattern, _leading), do: true

  defp root_element(bytes) when is_binary(bytes) do
    with true <- String.valid?(bytes),
         markup = String.replace(bytes, ~r/<!--.*?-->/s, ""),
         [_match, element] <- Regex.run(~r/<\s*([A-Za-z_][A-Za-z0-9_.:-]*)/, markup) do
      element |> String.downcase() |> String.split(":") |> List.last()
    else
      _unrooted -> nil
    end
  end

  @doc "The essence of one stream, from its codec and, where the codec has both, a probed parameter."
  @spec stream_essence(map()) :: :lossy | :lossless | :unknown
  def stream_essence(%{"codec_name" => codec} = stream) do
    case Map.fetch(registry()["codecs"], codec) do
      {:ok, essence} when is_binary(essence) -> to_essence(essence)
      {:ok, %{"parameter" => parameter} = rule} -> by_parameter(rule, stream[parameter])
      :error -> by_prefix(codec)
    end
  end

  def stream_essence(_stream_without_codec), do: :unknown

  defp by_parameter(%{"cases" => cases} = rule, value) do
    case Map.fetch(cases, value) do
      {:ok, essence} -> to_essence(essence)
      :error when is_nil(value) -> :unknown
      :error -> rule |> Map.get("otherwise", "unknown") |> to_essence()
    end
  end

  defp by_prefix(codec) do
    Enum.find_value(registry()["codec_prefixes"], :unknown, fn {prefix, essence} ->
      if String.starts_with?(codec, prefix), do: to_essence(essence)
    end)
  end

  @doc "The class and essence of a format whose files carry no streams, or nil."
  @spec streamless_format(String.t()) :: %{class: atom(), essence: atom()} | nil
  def streamless_format(format) do
    case registry()["streamless_formats"][format] do
      nil ->
        nil

      %{"class" => class, "essence" => essence} ->
        %{class: to_class(class), essence: to_essence(essence)}
    end
  end

  @doc "The class and essence an archive format takes where its entries corroborate it, or nil."
  @spec archive_format(String.t()) :: %{class: atom(), essence: atom()} | nil
  def archive_format(format) do
    case registry()["archive_formats"][format] do
      nil ->
        nil

      %{"class" => class, "essence" => essence} ->
        %{class: to_class(class), essence: to_essence(essence)}
    end
  end

  @doc "Whether an archive entry is one a surface could render."
  @spec renderable_entry?(String.t()) :: boolean()
  def renderable_entry?(name) do
    extension = name |> Path.extname() |> String.trim_leading(".") |> String.downcase()

    extension in registry()["renderable_entries"]["extensions"]
  end

  @doc "Whether an archive entry is worth opening to see if it is a metadata document."
  @spec container_candidate?(String.t()) :: boolean()
  def container_candidate?(name) do
    extension = name |> Path.extname() |> String.trim_leading(".") |> String.downcase()

    extension in registry()["container_documents"]["extensions"]
  end

  @doc "Whether these bytes are a metadata document the registry names, by their root element."
  @spec container_document?(binary()) :: boolean()
  def container_document?(bytes) when is_binary(bytes),
    do: root_element(bytes) in registry()["container_documents"]["roots"]

  @doc "The most a metadata document inside a container may weigh."
  @spec container_document_ceiling() :: pos_integer()
  def container_document_ceiling, do: registry()["container_documents"]["byte_ceiling"]

  @doc "The system identifiers of the W3C XHTML document type definitions."
  @spec published_dtds() :: [String.t()]
  def published_dtds,
    do: registry() |> Map.fetch!("published_dtds") |> Map.fetch!("system_identifiers")

  @doc "How much of a file's head a deployment signature can need."
  @spec signature_span() :: pos_integer()
  def signature_span do
    registry()["byte_signatures"]
    |> Enum.map(&(&1["offset"] + byte_size(bytes_of(&1))))
    |> Enum.max()
  end

  @doc "The format a deployment signature names for these bytes, or nil where none matches."
  @spec byte_signature(binary()) :: String.t() | nil
  def byte_signature(head) when is_binary(head) do
    Enum.find_value(registry()["byte_signatures"], fn signature ->
      expected = bytes_of(signature)
      offset = signature["offset"]

      if byte_size(head) >= offset + byte_size(expected) and
           binary_part(head, offset, byte_size(expected)) == expected do
        signature["format"]
      end
    end)
  end

  defp bytes_of(signature), do: Base.decode16!(signature["hex"], case: :lower)

  @doc "Whether a probed container holds a still image rather than moving pictures."
  @spec image_container?(String.t() | nil) :: boolean()
  def image_container?(format_name), do: format_name in registry()["image_containers"]

  @doc "The category the file's own embedded tags name, or nil where they name none."
  @spec category_from_tags(atom(), map()) :: String.t() | nil
  def category_from_tags(class, tags) do
    class = Atom.to_string(class)

    Enum.find_value(registry()["category_evidence"], fn rule ->
      if class in rule["classes"], do: decided_by(rule, tags)
    end)
  end

  defp decided_by(%{"values" => values, "tag" => tag}, tags), do: values[folded(tags[tag])]

  defp decided_by(%{"present" => category, "tag" => tag}, tags),
    do: if(stated?(tags[tag]), do: category)

  defp stated?(nil), do: false
  defp stated?(value), do: String.trim(value) != ""

  defp folded(nil), do: nil
  defp folded(value), do: value |> String.trim() |> String.downcase()

  @doc "The category a companion's kind is."
  @spec companion_category(String.t()) :: String.t()
  def companion_category(companion_kind),
    do: Map.fetch!(registry()["categories"]["companion"], companion_kind)

  @doc "Every category a companion is placed as."
  @spec companion_categories() :: [String.t()]
  def companion_categories,
    do: registry()["categories"]["companion"] |> Map.values() |> Enum.uniq() |> Enum.sort()

  @doc "The category a release takes."
  @spec release_category() :: String.t()
  def release_category, do: Map.fetch!(registry()["categories"], "release")

  @doc "The category a track of a release takes."
  @spec track_category() :: String.t()
  def track_category, do: Map.fetch!(registry()["categories"], "audio")

  @doc "The category a format alone says a holding is, or nil."
  @spec category_from_format(String.t()) :: String.t() | nil
  def category_from_format(format) do
    case registry()["streamless_formats"][format] do
      nil -> nil
      rule -> rule["category"]
    end
  end

  @doc "The category a broad class says a holding is, or nil."
  @spec category_from_class(atom()) :: String.t() | nil
  def category_from_class(class),
    do: registry()["class_evidence"]["of_class"][Atom.to_string(class)]

  @doc "The kinds a person can say a file of a broad class is, in the order they are offered."
  @spec said_kinds(atom()) :: [String.t()]
  def said_kinds(class),
    do: Map.get(registry()["said_kinds"]["of_class"], Atom.to_string(class), [])

  @doc "The separator a container writes between several values in one tag, or nil."
  @spec tag_separator(String.t() | nil) :: String.t() | nil
  def tag_separator(nil), do: nil
  def tag_separator(format_name), do: registry()["tag_separators"]["of_format"][format_name]

  @doc "Whether a container's own tags are reported on its audio stream."
  @spec tags_on_stream?(String.t()) :: boolean()
  def tags_on_stream?(format_name) when is_binary(format_name),
    do: format_name in formats_tagged_on_stream()

  @doc "The formats whose own tags the probe reports on the audio stream."
  @spec formats_tagged_on_stream() :: [String.t()]
  def formats_tagged_on_stream, do: registry()["stream_tags"]["of_format"]

  @doc "Who a holding of this category credits, per level, or nil where the registry names none."
  @spec credits_of_category(String.t()) ::
          %{optional(:work | :expression) => %{String.t() => [String.t()]}} | nil
  def credits_of_category(category) do
    case registry()["credit_evidence"]["of_category"][category] do
      nil ->
        nil

      per_level ->
        Map.new(per_level, fn
          {"work", roles} -> {:work, roles}
          {"expression", roles} -> {:expression, roles}
        end)
    end
  end

  @doc "What names a reading and what orders its parts."
  @spec audiobook() :: %{titled_by: [String.t()], sequenced_by: [String.t()]}
  def audiobook do
    %{"titled_by" => titled_by, "sequenced_by" => sequenced_by} = registry()["audiobooks"]

    %{titled_by: titled_by, sequenced_by: sequenced_by}
  end

  @doc "The number the name of a reading's file gives its part, or nil where it gives none."
  @spec part_number(String.t()) :: non_neg_integer() | nil
  def part_number(stem) do
    numbered = Regex.compile!(Map.fetch!(registry()["audiobooks"], "numbered_in_name"), "u")

    with [digits] <- Regex.run(numbered, stem, capture: :all_but_first),
         do: String.to_integer(digits)
  end

  @doc "The tags that state when a manifestation was issued, in the order they are read."
  @spec issued_by() :: [String.t()]
  def issued_by, do: registry()["dates"]["issued_by"]

  @doc "The tags that name the label or publisher that issued a release, in the order read."
  @spec issuers() :: [String.t()]
  def issuers, do: Map.fetch!(registry()["issuers"], "named_by")

  @doc "The categorization scheme a medium's carrier is recorded under."
  @spec carrier_scheme() :: String.t()
  def carrier_scheme, do: Map.fetch!(registry()["carriers"], "scheme")

  @doc "The tags that state the carrier a medium was issued on, in the order read."
  @spec carriers_stated_by() :: [String.t()]
  def carriers_stated_by, do: Map.fetch!(registry()["carriers"], "stated_by")

  @doc "Every category placement can record."
  @spec recordable_categories() :: [String.t()]
  def recordable_categories do
    defaults =
      registry()["categories"]
      |> Map.values()
      |> Enum.flat_map(fn
        category when is_binary(category) -> [category]
        per_kind when is_map(per_kind) -> Map.values(per_kind)
      end)

    tagged = Enum.flat_map(registry()["category_evidence"], &stated_by/1)
    filed = for {_segment, rule} <- of_segment(), do: rule["category"]
    beside = for {_root, rule} <- of_root(), rule["category"], do: rule["category"]
    named = for {_name, rule} <- names_members(), do: rule["category"]

    from_format =
      for {_format, rule} <- registry()["streamless_formats"],
          rule["category"],
          do: rule["category"]

    from_class = Map.values(registry()["class_evidence"]["of_class"])

    (defaults ++
       tagged ++
       serial_categories() ++
       filed ++ [extra_category()] ++ beside ++ named ++ from_format ++ from_class)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @typedoc "What a path states: the category, the series it names, and the directories an extra may belong to, nearest first."
  @type filed :: %{
          category: String.t(),
          serial_name: String.t() | nil,
          extra_of: [String.t()]
        }

  @doc "What the path of a holding in the inbox states about it, or nil where it states nothing."
  @spec path_evidence(String.t(), atom()) :: filed() | nil
  def path_evidence(path, media_class), do: path_evidence(nil, path, media_class)

  @doc "What a path states where a library root's name is its outermost directory, or nil."
  @spec path_evidence(String.t() | nil, String.t(), atom()) :: filed() | nil
  def path_evidence(root, path, media_class) do
    outermost = if root, do: [String.replace(root, ["-", "_"], " ")], else: []
    directories = outermost ++ (path |> Path.split() |> Enum.drop(-1))

    case filed_under(directories, media_class) do
      nil -> nil
      {index, rule} -> weighed(rule, directories, index, length(outermost), Path.basename(path))
    end
  end

  defp weighed(rule, directories, index, outermost, file) do
    beneath = Enum.drop(directories, index + 1)
    stem = Path.rootname(file)

    cond do
      rule["category"] not in extras()["of_categories"] ->
        stated(rule, directories, index)

      sample?(beneath, stem) ->
        nil

      extra?(beneath, stem) ->
        extra(rule, directories, beneath, index, outermost)

      rule["serial_named_by_segment"] == nil and file_name_number(file) != nil ->
        nil

      true ->
        stated(rule, directories, index)
    end
  end

  defp extras, do: registry()["path_evidence"]["extras"]
  defp samples, do: registry()["path_evidence"]["samples"]

  defp sample?(beneath, stem) do
    Enum.any?(beneath, &(String.downcase(&1) in samples()["segments"])) or
      Regex.match?(Regex.compile!(samples()["file_name"], "iu"), stem)
  end

  defp extra?(beneath, stem) do
    Enum.any?(beneath, &extras_segment?/1) or
      Regex.match?(Regex.compile!(extras()["file_name"], "iu"), stem)
  end

  defp extras_segment?(segment) do
    named = String.downcase(segment)

    named in extras()["segments"] or Enum.any?(extras()["ending"], &String.ends_with?(named, &1))
  end

  defp extra(rule, directories, beneath, index, outermost) do
    holding = Enum.take_while(beneath, &(not extras_segment?(&1)))
    nearest = length(holding)
    widest = if rule["serial_named_by_segment"], do: 1, else: nearest

    if holding == [] do
      nil
    else
      belongs =
        for count <- nearest..widest//-1 do
          directories |> Enum.take(index + 1 + count) |> Enum.drop(outermost) |> Path.join()
        end

      %{category: extras()["category"], serial_name: nil, extra_of: belongs}
    end
  end

  @doc "The category an extra of a film or a series takes."
  @spec extra_category() :: String.t()
  def extra_category, do: extras()["category"]

  @file_name_marker ~r/(?<![[:alnum:]])s(?<season>\d{1,3})[ ._-]?e(?<episode>\d{1,4})(?!\d)/i

  @doc "The season and episode a file's name carries as a media manager writes them, or nil."
  @spec file_name_number(String.t()) :: %{String.t() => String.t()} | nil
  def file_name_number(file_name), do: Regex.named_captures(@file_name_marker, file_name)

  @doc "The directory names that file a broad class under a category."
  @spec directories_filing(String.t(), String.t()) :: [String.t()]
  def directories_filing(media_class, category) do
    for {segment, %{"category" => ^category, "classes" => classes}} <- of_segment(),
        media_class in classes,
        do: segment
  end

  defp of_segment, do: registry()["path_evidence"]["of_segment"]
  defp of_root, do: registry()["sidecar_documents"]["of_root"]
  defp names_members, do: registry()["sidecar_documents"]["names_members"]

  defp stated_by(%{"values" => values}), do: Map.values(values)
  defp stated_by(%{"present" => category}), do: [category]

  defp filed_under(directories, media_class) do
    directories
    |> Enum.with_index()
    |> Enum.reverse()
    |> Enum.find_value(fn {segment, index} ->
      rule = of_segment()[String.downcase(segment)]

      if rule && Atom.to_string(media_class) in Map.fetch!(rule, "classes"), do: {index, rule}
    end)
  end

  defp stated(rule, directories, index) do
    %{
      category: Map.fetch!(rule, "category"),
      serial_name: serial_name(rule, directories, index),
      extra_of: []
    }
  end

  defp serial_name(%{"serial_named_by_segment" => further}, directories, index),
    do: Enum.at(directories, index + further)

  defp serial_name(_naming_none, _directories, _index), do: nil

  @doc "The serial a holding of this category is an issue of, or nil where the category belongs to none."
  @spec serial_of(String.t()) ::
          %{
            category: String.t(),
            named_by: [String.t()],
            numbered_by: [String.t()],
            seasoned_by: [String.t()],
            episodes_per_season: pos_integer() | nil
          }
          | nil
  def serial_of(category) do
    case registry()["serials"]["of_category"][category] do
      nil ->
        nil

      %{"category" => serial, "named_by" => named_by, "numbered_by" => numbered_by} = rule ->
        %{
          category: serial,
          named_by: named_by,
          numbered_by: numbered_by,
          seasoned_by: rule["seasoned_by"] || [],
          episodes_per_season: rule["episodes_per_season"]
        }
    end
  end

  @doc "The figure a serial's season is multiplied by to number its issues, or nil where none."
  @spec season_stride(String.t() | nil) :: pos_integer() | nil
  def season_stride(serial_category) do
    Enum.find_value(registry()["serials"]["of_category"], fn {_issue, rule} ->
      rule["category"] == serial_category and rule["episodes_per_season"]
    end)
  end

  @doc "What a metadata document with this root element is about, or nil where the registry names none."
  @spec sidecar_document(String.t() | nil, map()) ::
          %{
            describes: :holding | :whole,
            category: String.t() | nil,
            fields_as: %{String.t() => String.t()}
          }
          | nil
  def sidecar_document(root, fields \\ %{})

  def sidecar_document(nil, _fields), do: nil

  def sidecar_document(root, fields) do
    case registry()["sidecar_documents"]["of_root"][root] do
      nil ->
        nil

      rule ->
        %{
          describes: describes(rule["describes"]),
          category: decides(rule, fields),
          fields_as: Map.get(rule, "fields_as", %{})
        }
    end
  end

  defp decides(%{"when" => named} = rule, fields) do
    if Enum.any?(named, &Map.has_key?(fields, &1)), do: rule["category"]
  end

  defp decides(rule, _fields), do: rule["category"]

  defp describes("holding"), do: :holding
  defp describes("whole"), do: :whole

  @doc "The root element a document begins with, or nil where the bytes are not markup."
  @spec document_root(binary()) :: String.t() | nil
  def document_root(bytes), do: root_element(bytes)

  @doc "How much of a sidecar document is read."
  @spec sidecar_ceiling() :: pos_integer()
  def sidecar_ceiling, do: registry()["sidecar_documents"]["byte_ceiling"]

  @doc "The rule for a document that names the files it is about by path, or nil."
  @spec members_named_by(String.t()) ::
          %{category: String.t(), fields_as: %{String.t() => String.t()}} | nil
  def members_named_by(file_name) do
    case registry()["sidecar_documents"]["names_members"][String.downcase(file_name)] do
      nil -> nil
      rule -> %{category: rule["category"], fields_as: rule["fields_as"]}
    end
  end

  @doc "Every category that is a serial work rather than an issue of one."
  @spec serial_categories() :: [String.t()]
  def serial_categories do
    for {_issue, rule} <- registry()["serials"]["of_category"], do: rule["category"]
  end

  @doc "The media type a format is served as, or `application/octet-stream` where none is mapped."
  @spec media_type(String.t()) :: String.t()
  def media_type(format),
    do: Map.get(registry()["media_types"], format, "application/octet-stream")

  @doc "What a household calls the format."
  @spec format_name(String.t()) :: String.t()
  def format_name(format) do
    case fetch_format_name(format) do
      {:ok, name} -> name
      :error -> name_of_media_type(media_type(format))
    end
  end

  @doc "The name the registry gives a format, or `:error` where it names none."
  @spec fetch_format_name(String.t()) :: {:ok, String.t()} | :error
  def fetch_format_name(format) do
    %{"format_names" => %{"of_format" => named}, "media_types" => media_types} = registry()

    with :error <- Map.fetch(named, format),
         {:ok, media_type} <- Map.fetch(media_types, format),
         do: {:ok, name_of_media_type(media_type)}
  end

  @doc "The name of every format the registry names."
  @spec format_names() :: %{String.t() => String.t()}
  def format_names do
    %{"format_names" => %{"of_format" => named}, "media_types" => media_types} = registry()

    for format <- Map.keys(media_types) ++ Map.keys(named), into: %{} do
      {format, format_name(format)}
    end
  end

  @doc "What a household calls what is served under a media type."
  @spec name_of_media_type(String.t()) :: String.t()
  def name_of_media_type(media_type) do
    registry()
    |> Map.fetch!("format_names")
    |> Map.fetch!("of_media_type")
    |> Map.fetch!(media_type)
  end

  @doc "The standard format a broad class is normalized into, or nil."
  @spec standard_format(atom()) :: map() | nil
  def standard_format(class), do: registry()["standard_formats"][Atom.to_string(class)]

  @essences %{
    "lossy" => :lossy,
    "lossless" => :lossless,
    "unknown" => :unknown,
    "not_applicable" => :not_applicable
  }

  @classes %{
    "companion" => :companion,
    "audio" => :audio,
    "video" => :video,
    "image" => :image,
    "text" => :text,
    "package" => :package,
    "software" => :software
  }

  @doc "The essences and classes this registry admits."
  @spec vocabularies() :: %{essences: [atom()], classes: [atom()]}
  def vocabularies,
    do: %{essences: Map.values(@essences), classes: Map.values(@classes)}

  defp to_essence(essence), do: Map.fetch!(@essences, essence)

  defp to_class(class), do: Map.fetch!(@classes, class)

  defp registry do
    case :persistent_term.get(@key, nil) do
      nil ->
        loaded =
          :pluteus
          |> :code.priv_dir()
          |> Path.join("registries/ingest.json")
          |> File.read!()
          |> Jason.decode!()

        :persistent_term.put(@key, loaded)
        loaded

      loaded ->
        loaded
    end
  end
end
