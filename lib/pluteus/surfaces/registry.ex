defmodule Pluteus.Surfaces.Registry do
  @moduledoc """
  The surface values spec-10 §20 holds: the nomen schemes of §6.4, the browse modes of
  §9.2 with the facets of §9.3, the per-category presentation of §12.1, the seek
  granularities of §12.3, the text track classifications of §17.4 and the accessibility
  vocabularies of §17.3.

  **§12.1 carries the shape of the category table and this registry carries its values.**
  A category placement can record and this registry omits is a holding no surface knows
  how to present, so `category_presentation/1` raises on one rather than answering.

  **An affordance is here only where something can establish it** (§17.3): each one is
  read from a container's own stream dispositions, and a hazard is not establishable from
  bytes at all, so every hazard is one a person asserts.
  """

  alias Pluteus.Catalog.Credit
  alias Pluteus.Matching.Registry, as: MatchingRegistry
  alias Pluteus.Registry

  @source "surfaces"

  @doc """
  The scheme reserved for an ordering nomen (§6.4).

  An ordering nomen is a nomen of its own and never a transliteration of another, because
  §6.4 forbids generating a reading as spec-01 §7.2 forbids inferring a language.
  """
  @spec ordering_scheme() :: String.t()
  def ordering_scheme, do: Map.fetch!(fetch("nomen_schemes"), "ordering")

  @doc """
  Every scheme a nomen may be in: the interface's own, and the external identifier schemes
  spec-05 registers, which are read from there rather than listed twice.
  """
  @spec nomen_schemes() :: [String.t()]
  def nomen_schemes,
    do: Map.fetch!(fetch("nomen_schemes"), "known") ++ MatchingRegistry.schemes()

  @doc """
  Every browse mode of §9.2, in the order the top level offers them.
  """
  @spec browse_modes() :: [String.t()]
  def browse_modes, do: modes() |> Map.keys() |> Enum.sort()

  @doc """
  One browse mode: what it is, the facets its surface opens with, and the facets that may
  bound an index too long to be one.
  """
  @spec browse_mode(String.t()) :: map()
  def browse_mode(mode), do: Map.fetch!(modes(), mode)

  @doc """
  The axes a facet may be taken on (§9.3).
  """
  @spec facets() :: [String.t()]
  def facets, do: fetch("browse_modes") |> Map.fetch!("facets") |> Map.fetch!("known")

  @doc """
  The narrowings taken over the requesting principal's own consumption (§14.3): carried
  by an address like a facet, and never counted.
  """
  @spec own_narrowings() :: [String.t()]
  def own_narrowings,
    do: fetch("browse_modes") |> Map.fetch!("own_narrowings") |> Map.fetch!("known")

  @doc """
  How a category is presented: the primary surface, the selectors it honours, and the
  presentation assets it requires (§12.1).

  A category the registry does not name raises, rather than being presented as though it
  were something else.
  """
  @spec category_presentation(String.t()) :: map()
  def category_presentation(category), do: Map.fetch!(presentations(), category)

  @doc """
  Every category the registry holds a presentation for.
  """
  @spec presented_categories() :: [String.t()]
  def presented_categories, do: presentations() |> Map.keys() |> Enum.sort()

  @doc """
  Whether a holding of this category is played rather than read or looked at.

  §12.1 gives each category one primary surface, and only three of them run a medium
  against a clock: a transport with a queue, a transport with a chapter list, and a
  player. A document is read and a photograph is looked at, so neither has a position to
  be at and neither is offered a control that would claim otherwise.

  Every surface the registry names has a clause here and there is no catch-all, so a
  surface added to the table raises until someone says which of the two it is. The
  alternative is a new surface silently joining the unplayable, which is the answer that
  looks like nothing happened.
  """
  @spec plays?(String.t()) :: boolean()
  def plays?(category), do: surface_of(category) == "play"

  @doc """
  Whether a holding of this category is watched: played by a surface holding its own
  picture rather than by the transport, which has none to show it on.

  A holding nothing has categorized is not known to be, and is answered as that.
  """
  @spec watched?(String.t() | nil) :: boolean()
  def watched?(nil), do: false

  def watched?(category),
    do: category_presentation(category)["primary_surface"] == "player"

  @doc """
  The path segment beneath a res's own address at which its category is presented, or
  nil where the category is presented by the entity page itself.

  §10.1 admits a path subordinate to the address a res already has, and §12.1 says which
  surface belongs to which category. Three segments carry the eight surfaces that are
  not the entity page, because what a person does with a holding is play it, read it or
  look at it — a transport with a queue and a transport with a chapter list differ in
  what they draw beside the medium and not in that.

  One clause per surface the registry names, and no catch-all: a surface added to that
  table raises here until someone says where it is addressed.
  """
  @spec surface_of(String.t()) :: String.t() | nil
  def surface_of(category) do
    category |> category_presentation() |> Map.fetch!("primary_surface") |> addressed()
  end

  @doc """
  Every path segment a surface is addressed at, which is what the router builds from.
  """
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

  @doc """
  How a category is identified on a surface: the glyph that says which it is, the broad
  class whose colour groups it, the word a household uses for them, the word for one of
  them, and the word a list of them is counted by.

  Raises for a category nothing draws. A companion is the case: it is never presented as
  a holding, so it carries no glyph and no colour, and a surface reaching for one has
  mistaken what it is looking at rather than found a gap to fill in.
  """
  @spec category_icon(String.t()) :: %{
          glyph: String.t(),
          class: String.t(),
          name: String.t(),
          one: String.t(),
          members: String.t() | nil,
          counted: String.t()
        }
  def category_icon(category) do
    %{"glyph" => glyph, "class" => class, "name" => name, "one" => one, "counted" => counted} =
      drawn = fetch("category_icons") |> Map.fetch!("of_category") |> Map.fetch!(category)

    %{
      glyph: glyph,
      class: class,
      name: name,
      one: one,
      members: drawn["members"],
      counted: counted
    }
  end

  @doc """
  The words a pair of holdings is asked about in (spec-03 §8.3): what each level of
  sameness is called, and the noun for each kind of res a decision can put in the bin.

  Halves of one category take its words, and `nil` stands for halves of two categories
  or of none, which take the unshared words. Every category a holding is placed as has
  words, a companion's among them; any other raises.
  """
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

  @doc """
  The sentences a level of sameness is described in, each with the placeholders the
  `sameness` entry names. Keyed by the sentence's name in the registry.
  """
  @spec sameness_said() :: %{String.t() => String.t()}
  def sameness_said,
    do: fetch("sameness") |> Map.fetch!("said") |> Map.drop(~w(digital_item item))

  @doc """
  How a category's maker is named for several holdings at once: the credit role it is
  recorded in, and the words the selection's action is said in, with `{count}` where the
  number selected goes. Nil for a category that credits no maker a person names here,
  which is a designed absence: the action is not offered for it.
  """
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

  # A role is one the credit schema holds, read back against its own list rather than made
  # into an atom from the registry's spelling.
  defp credit_role!(role) do
    Enum.find(Credit.roles(), &(Atom.to_string(&1) == role)) ||
      raise ArgumentError, "the makers registry names #{role}, which no credit is held in"
  end

  @doc """
  Every category whose maker a selection may name.
  """
  @spec maker_categories() :: [String.t()]
  def maker_categories, do: fetch("makers") |> Map.fetch!("of_category") |> Map.keys()

  @doc """
  What one value of the performance attribute is called: its name, what choosing it
  claims, and how one recording of the kind is said in a sentence. A value the registry
  does not word raises.
  """
  @spec recording_kind(String.t()) :: %{name: String.t(), described: String.t(), one: String.t()}
  def recording_kind(value) do
    %{"name" => name, "described" => described, "one" => one} =
      fetch("recording_kinds") |> Map.fetch!("of_value") |> Map.fetch!(value)

    %{name: name, described: described, one: one}
  end

  @doc """
  Every value of the performance attribute the registry words.
  """
  @spec recording_kinds() :: [String.t()]
  def recording_kinds, do: fetch("recording_kinds") |> Map.fetch!("of_value") |> Map.keys()

  @doc """
  What choosing no kind is called.
  """
  @spec unsaid_kind() :: String.t()
  def unsaid_kind, do: fetch("recording_kinds") |> Map.fetch!("unsaid")

  @doc """
  Every category whose pairs are asked about in its own words.
  """
  @spec sameness_categories() :: [String.t()]
  def sameness_categories,
    do: fetch("sameness") |> Map.fetch!("of_category") |> Map.keys() |> Enum.sort()

  @doc """
  Every category something draws.
  """
  @spec drawn_categories() :: [String.t()]
  def drawn_categories,
    do: fetch("category_icons") |> Map.fetch!("of_category") |> Map.keys() |> Enum.sort()

  @doc """
  The small and large position steps of §12.3, in the unit the medium is measured along.
  """
  @spec seek_granularity(String.t() | atom()) :: map()
  def seek_granularity(unit),
    do: fetch("seek_granularities") |> Map.fetch!("of_unit") |> Map.fetch!(to_string(unit))

  @doc """
  Whether a category is browsed as a tile in §12.1's justified grid.
  """
  @spec gridded?(String.t() | nil) :: boolean()
  def gridded?(category), do: category in Map.fetch!(fetch("justified_grid"), "categories")

  @doc """
  How far one press of a player's back and forward controls moves its position, in
  milliseconds (A.8.7).
  """
  @spec seek_intervals() :: %{back: pos_integer(), forward: pos_integer()}
  def seek_intervals do
    %{"back" => back, "forward" => forward} = fetch("seek_intervals")

    %{back: back, forward: forward}
  end

  @doc """
  What a person calls the codec an audio stream is encoded in (§8.5). A codec the registry
  names in neither table raises, rather than reaching a surface as the probe's identifier.
  """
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

  @doc """
  Whether a category carries spoken word, which is where §12.3 offers a playback speed.
  """
  @spec spoken_word?(String.t() | nil) :: boolean()
  def spoken_word?(category), do: category in Map.fetch!(fetch("spoken_word"), "categories")

  @doc """
  The classifications a text track may carry (§17.4).
  """
  @spec text_track_classifications() :: [String.t()]
  def text_track_classifications, do: Map.fetch!(fetch("text_track_classifications"), "known")

  @doc """
  The classification a text track carries where no container flag establishes one.
  """
  @spec unknown_classification() :: String.t()
  def unknown_classification, do: Map.fetch!(fetch("text_track_classifications"), "default")

  @doc """
  The classifications a text track's container flags establish, in the order §17.4 lists
  them, or the unknown one alone where no flag it carries establishes any.
  """
  @spec classifications_of([String.t()]) :: [String.t()]
  def classifications_of(dispositions) do
    of_disposition = Map.fetch!(fetch("text_track_classifications"), "of_disposition")
    flagged = for flag <- dispositions, classified = of_disposition[flag], do: classified

    case Enum.filter(text_track_classifications(), &(&1 in flagged)) do
      [] -> [unknown_classification()]
      established -> established
    end
  end

  @doc """
  The dispositions the marks in a subtitle file's name stand for. A mark the registry does
  not list stands for none.
  """
  @spec dispositions_marked([String.t()]) :: [String.t()]
  def dispositions_marked(marks) do
    of_mark = Map.fetch!(fetch("text_track_classifications"), "file_marks")

    marks |> Enum.flat_map(&List.wrap(of_mark[String.downcase(&1)])) |> Enum.uniq()
  end

  @doc """
  What a classification is called in a track picker.
  """
  @spec classification_name(String.t()) :: String.t()
  def classification_name(classification),
    do: fetch("text_track_classifications") |> Map.fetch!("named") |> Map.fetch!(classification)

  @doc """
  What an audio track's container flags say it is, in a track picker's words, in the
  order the registry lists them.
  """
  @spec audio_kinds_of([String.t()]) :: [String.t()]
  def audio_kinds_of(dispositions) do
    fetch("audio_track_kinds")
    |> Map.fetch!("of_disposition")
    |> Enum.sort()
    |> Enum.filter(fn {flag, _said} -> flag in dispositions end)
    |> Enum.map(fn {_flag, said} -> said end)
  end

  @doc """
  Whether a subtitle codec carries pictures of text rather than the text. A codec the
  registry lists as neither raises: nothing here has met it.
  """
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

  @doc """
  The accessibility affordances a res may be recorded as carrying (§17.3).
  """
  @spec affordances() :: [String.t()]
  def affordances, do: fetch("accessibility") |> Map.fetch!("affordances") |> Map.keys()

  @doc """
  The hazards a res may be recorded as carrying (§17.3), each of them a person's assertion.
  """
  @spec hazards() :: [String.t()]
  def hazards, do: fetch("accessibility") |> Map.fetch!("hazards") |> Map.keys()

  defp modes, do: fetch("browse_modes") |> Map.fetch!("modes")

  defp presentations, do: fetch("category_presentation") |> Map.fetch!("of_category")

  defp fetch(key), do: Map.fetch!(registry(), key)

  defp registry, do: Registry.read(@source)
end
