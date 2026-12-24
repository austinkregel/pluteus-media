defmodule Pluteus.Surfaces.Registry do
  @moduledoc "The surface values the registry holds."

  alias Pluteus.Catalog.Credit
  alias Pluteus.Matching.Registry, as: MatchingRegistry
  alias Pluteus.Registry

  @source "surfaces"

  @doc "The scheme reserved for an ordering nomen."
  @spec ordering_scheme() :: String.t()
  def ordering_scheme, do: Map.fetch!(fetch("nomen_schemes"), "ordering")

  @doc "Every scheme a nomen may be in."
  @spec nomen_schemes() :: [String.t()]
  def nomen_schemes,
    do: Map.fetch!(fetch("nomen_schemes"), "known") ++ MatchingRegistry.schemes()

  @doc "Every browse mode, sorted by name."
  @spec browse_modes() :: [String.t()]
  def browse_modes, do: modes() |> Map.keys() |> Enum.sort()

  @doc "One browse mode."
  @spec browse_mode(String.t()) :: map()
  def browse_mode(mode), do: Map.fetch!(modes(), mode)

  @doc "The axes a facet may be taken on."
  @spec facets() :: [String.t()]
  def facets, do: fetch("browse_modes") |> Map.fetch!("facets") |> Map.fetch!("known")

  @doc "The narrowings taken over the requesting principal's own consumption."
  @spec own_narrowings() :: [String.t()]
  def own_narrowings,
    do: fetch("browse_modes") |> Map.fetch!("own_narrowings") |> Map.fetch!("known")

  @doc "How a category is presented: its primary surface, selectors and assets."
  @spec category_presentation(String.t()) :: map()
  def category_presentation(category), do: Map.fetch!(presentations(), category)

  @doc "Every category the registry holds a presentation for."
  @spec presented_categories() :: [String.t()]
  def presented_categories, do: presentations() |> Map.keys() |> Enum.sort()

  @doc "Whether a holding of this category is played rather than read or looked at."
  @spec plays?(String.t()) :: boolean()
  def plays?(category), do: surface_of(category) == "play"

  @doc "Whether a holding of this category is watched."
  @spec watched?(String.t() | nil) :: boolean()
  def watched?(nil), do: false

  def watched?(category),
    do: category_presentation(category)["primary_surface"] == "player"

  @doc "The path segment beneath a res's own address at which its category is presented, or nil."
  @spec surface_of(String.t()) :: String.t() | nil
  def surface_of(category) do
    category |> category_presentation() |> Map.fetch!("primary_surface") |> addressed()
  end

  @doc "Every path segment a surface is addressed at."
  @spec surfaces() :: [String.t()]
  def surfaces do
    presented_categories()
    |> Enum.map(&surface_of/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp addressed("transport and queue"), do: "play"
  defp addressed("transport and chapter list"), do: "play"
  defp addressed("player"), do: "play"
  defp addressed("viewer in a justified grid"), do: "view"
  defp addressed("scan beside its transcript"), do: "read"
  defp addressed("reader"), do: "read"
  defp addressed("page reader"), do: "read"
  defp addressed("its entity page, listing its episodes"), do: nil
  defp addressed("its entity page, listing its issues"), do: nil
  defp addressed("its entity page, and no player"), do: nil
  defp addressed("never its own surface"), do: nil

  @doc "How a category is identified on a surface."
  @spec category_icon(String.t()) :: %{
          glyph: String.t(),
          outline: String.t(),
          class: String.t(),
          name: String.t(),
          one: String.t(),
          member: String.t() | nil,
          members: String.t() | nil,
          counted: String.t()
        }
  def category_icon(category) do
    %{
      "glyph" => glyph,
      "outline" => outline,
      "class" => class,
      "name" => name,
      "one" => one,
      "counted" => counted
    } = drawn = fetch("category_icons") |> Map.fetch!("of_category") |> Map.fetch!(category)

    %{
      glyph: glyph,
      outline: outline,
      class: class,
      name: name,
      one: one,
      member: drawn["member"],
      members: drawn["members"],
      counted: counted
    }
  end

  @doc "The words a pair of holdings is asked about in."
  @spec sameness(String.t() | nil) :: %{
          levels: %{atom() => String.t()},
          nouns: %{atom() => String.t()},
          expressions: String.t()
        }
  def sameness(category) do
    entry = fetch("sameness")
    said = Map.fetch!(entry, "said")

    words =
      case category do
        nil -> Map.fetch!(entry, "unshared")
        category -> entry |> Map.fetch!("of_category") |> Map.fetch!(category)
      end

    %{
      levels:
        Map.new(~w(same_work same_expression same_manifestation same_holding)a, fn level ->
          {level, Map.fetch!(words, Atom.to_string(level))}
        end),
      nouns: %{
        work: Map.fetch!(words, "work"),
        expression: Map.fetch!(words, "expression"),
        manifestation: Map.fetch!(words, "manifestation"),
        digital_item: Map.fetch!(said, "digital_item"),
        item: Map.fetch!(said, "item")
      },
      expressions: Map.fetch!(words, "expressions")
    }
  end

  @doc "The sentences a level of sameness is described in, keyed by name."
  @spec sameness_said() :: %{String.t() => String.t()}
  def sameness_said,
    do: fetch("sameness") |> Map.fetch!("said") |> Map.drop(~w(digital_item item))

  @doc "How a category's maker is named for several holdings at once, or nil."
  @spec maker(String.t()) ::
          %{
            role: atom(),
            action: String.t(),
            asked_one: String.t(),
            asked_many: String.t(),
            commit: String.t(),
            replaces: String.t()
          }
          | nil
  def maker(category) do
    case fetch("makers") |> Map.fetch!("of_category") |> Map.fetch(category) do
      :error ->
        nil

      {:ok, words} ->
        %{
          role: words |> Map.fetch!("role") |> credit_role!(),
          action: Map.fetch!(words, "action"),
          asked_one: Map.fetch!(words, "asked_one"),
          asked_many: Map.fetch!(words, "asked_many"),
          commit: Map.fetch!(words, "commit"),
          replaces: Map.fetch!(words, "replaces")
        }
    end
  end

  defp credit_role!(role) do
    Enum.find(Credit.roles(), &(Atom.to_string(&1) == role)) ||
      raise ArgumentError, "the makers registry names #{role}, which no credit is held in"
  end

  @doc "Every category whose maker a selection may name."
  @spec maker_categories() :: [String.t()]
  def maker_categories, do: fetch("makers") |> Map.fetch!("of_category") |> Map.keys()

  @doc "What one value of the performance attribute is called."
  @spec recording_kind(String.t()) :: %{name: String.t(), described: String.t(), one: String.t()}
  def recording_kind(value) do
    %{"name" => name, "described" => described, "one" => one} =
      fetch("recording_kinds") |> Map.fetch!("of_value") |> Map.fetch!(value)

    %{name: name, described: described, one: one}
  end

  @doc "Every value of the performance attribute the registry words."
  @spec recording_kinds() :: [String.t()]
  def recording_kinds, do: fetch("recording_kinds") |> Map.fetch!("of_value") |> Map.keys()

  @doc "What choosing no kind is called."
  @spec unsaid_kind() :: String.t()
  def unsaid_kind, do: fetch("recording_kinds") |> Map.fetch!("unsaid")

  @doc "Every category whose pairs are asked about in its own words."
  @spec sameness_categories() :: [String.t()]
  def sameness_categories,
    do: fetch("sameness") |> Map.fetch!("of_category") |> Map.keys() |> Enum.sort()

  @doc "Every drawn category, in the order a shelf lists them: moving images, sound, text, pictures, then the rest."
  @spec shelved() :: [String.t()]
  def shelved, do: fetch("category_icons") |> Map.fetch!("shelved")

  @doc "Every category something draws."
  @spec drawn_categories() :: [String.t()]
  def drawn_categories,
    do: fetch("category_icons") |> Map.fetch!("of_category") |> Map.keys() |> Enum.sort()

  @doc "The small and large position steps, in the unit the medium is measured along."
  @spec seek_granularity(String.t() | atom()) :: map()
  def seek_granularity(unit),
    do: fetch("seek_granularities") |> Map.fetch!("of_unit") |> Map.fetch!(to_string(unit))

  @doc "Whether a category is browsed as a tile in the justified grid."
  @spec gridded?(String.t() | nil) :: boolean()
  def gridded?(category), do: category in Map.fetch!(fetch("justified_grid"), "categories")

  @doc "How far one press of a player's back and forward controls moves its position, in milliseconds."
  @spec seek_intervals() :: %{back: pos_integer(), forward: pos_integer()}
  def seek_intervals do
    %{"back" => back, "forward" => forward} = fetch("seek_intervals")

    %{back: back, forward: forward}
  end

  @doc "What a person calls the codec an audio stream is encoded in."
  @spec audio_codec_name(String.t()) :: String.t()
  def audio_codec_name(codec) do
    names = fetch("audio_codec_names")

    case Map.fetch(Map.fetch!(names, "of_codec"), codec) do
      {:ok, name} ->
        name

      :error ->
        Enum.find_value(Map.fetch!(names, "of_prefix"), fn {prefix, name} ->
          String.starts_with?(codec, prefix) && name
        end) ||
          raise ArgumentError,
                "#{inspect(codec)} is a codec the audio_codec_names registry does not name"
    end
  end

  @doc "What a person calls the channel layout an audio stream is in."
  @spec channel_layout_name(String.t()) :: String.t()
  def channel_layout_name(layout) do
    fetch("channel_layout_names") |> Map.fetch!("of_layout") |> Map.fetch!(layout)
  end

  @doc "Whether a category carries spoken word, where a playback speed is offered."
  @spec spoken_word?(String.t() | nil) :: boolean()
  def spoken_word?(category), do: category in Map.fetch!(fetch("spoken_word"), "categories")

  @doc "The classifications a text track may carry."
  @spec text_track_classifications() :: [String.t()]
  def text_track_classifications, do: Map.fetch!(fetch("text_track_classifications"), "known")

  @doc "The classification a text track carries where no container flag establishes one."
  @spec unknown_classification() :: String.t()
  def unknown_classification, do: Map.fetch!(fetch("text_track_classifications"), "default")

  @doc "The classifications a text track's container flags establish, or the unknown one alone."
  @spec classifications_of([String.t()]) :: [String.t()]
  def classifications_of(dispositions) do
    of_disposition = Map.fetch!(fetch("text_track_classifications"), "of_disposition")
    flagged = for flag <- dispositions, classified = of_disposition[flag], do: classified

    case Enum.filter(text_track_classifications(), &(&1 in flagged)) do
      [] -> [unknown_classification()]
      established -> established
    end
  end

  @doc "The dispositions the marks in a subtitle file's name stand for."
  @spec dispositions_marked([String.t()]) :: [String.t()]
  def dispositions_marked(marks) do
    of_mark = Map.fetch!(fetch("text_track_classifications"), "file_marks")

    marks |> Enum.flat_map(&List.wrap(of_mark[String.downcase(&1)])) |> Enum.uniq()
  end

  @doc "What a classification is called in a track picker."
  @spec classification_name(String.t()) :: String.t()
  def classification_name(classification),
    do: fetch("text_track_classifications") |> Map.fetch!("named") |> Map.fetch!(classification)

  @doc "What an audio track's container flags say it is, in a track picker's words."
  @spec audio_kinds_of([String.t()]) :: [String.t()]
  def audio_kinds_of(dispositions) do
    fetch("audio_track_kinds")
    |> Map.fetch!("of_disposition")
    |> Enum.sort()
    |> Enum.filter(fn {flag, _said} -> flag in dispositions end)
    |> Enum.map(fn {_flag, said} -> said end)
  end

  @doc "Whether a subtitle codec carries pictures of text rather than the text."
  @spec image_subtitle?(String.t()) :: boolean()
  def image_subtitle?(codec) do
    %{"image" => image, "text" => text} = fetch("subtitle_codecs")

    cond do
      codec in image ->
        true

      codec in text ->
        false

      true ->
        raise ArgumentError, "#{inspect(codec)} is a subtitle codec the registry lists as neither"
    end
  end

  @doc "The accessibility affordances a res may be recorded as carrying."
  @spec affordances() :: [String.t()]
  def affordances, do: fetch("accessibility") |> Map.fetch!("affordances") |> Map.keys()

  @doc "The hazards a res may be recorded as carrying, each asserted by a person."
  @spec hazards() :: [String.t()]
  def hazards, do: fetch("accessibility") |> Map.fetch!("hazards") |> Map.keys()

  defp modes, do: fetch("browse_modes") |> Map.fetch!("modes")

  defp presentations, do: fetch("category_presentation") |> Map.fetch!("of_category")

  defp fetch(key), do: Map.fetch!(registry(), key)

  defp registry, do: Registry.read(@source)
end
