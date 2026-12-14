defmodule Pluteus.Catalog.Address do
  @moduledoc """
  A region within a resource: the res naming the coordinate space, and the
  selector naming the region within it (§8.2).

  LRM addresses whole entities only, so a subtitle cue, a scene boundary and an OCR word
  position have no LRM form. This is the form.

  Every row is reified: it holds a primary identifier (§4) and is itself a res (§8.2).

  An address a derivation produced carries that derivation. Authored content is not
  anchored to one (spec-02 §3.3).

  The columns are the whole of §8.4's permitted basis. Byte offsets, frame numbers and
  absolute pixel coordinates are not in it, since a re-encode changes them.

  A `track` selector names one stream of a container by its kind, language, disposition
  and channel count, and its ordinal among streams alike in all four. A stream's index and
  codec are not recorded, since normalization may change both. A temporal or
  spatiotemporal selector may target a track address.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Res

  @selector_types ~w(temporal spatial spatiotemporal text_position text_quote page track)a

  @text_units ~w(character word)a

  @content ~w(expression manifestation item digital_item)a
  @carrier ~w(manifestation item digital_item)a

  @stream_kinds ~w(audio video subtitle)a

  @levels %{
    temporal: @content ++ [:address],
    spatiotemporal: @content ++ [:address],
    text_position: @content,
    text_quote: @content,
    spatial: @carrier,
    page: @carrier,
    track: @carrier
  }

  @castable ~w(
    id target_id target_kind selector_type derivation_id
    start_ms end_ms
    x_percent y_percent width_percent height_percent
    text_unit start_offset end_offset
    quote_exact quote_prefix quote_suffix
    page_number
    stream_kind stream_language stream_disposition stream_channels stream_ordinal
  )a

  @primary_key {:id, UUIDv7, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "addresses" do
    belongs_to :target, Res, define_field: false
    field :target_id, UUIDv7
    field :target_kind, Ecto.Enum, values: Res.kinds()

    field :selector_type, Ecto.Enum, values: @selector_types

    field :start_ms, :integer
    field :end_ms, :integer

    field :x_percent, :float
    field :y_percent, :float
    field :width_percent, :float
    field :height_percent, :float

    field :text_unit, Ecto.Enum, values: @text_units
    field :start_offset, :integer
    field :end_offset, :integer

    field :quote_exact, :string
    field :quote_prefix, :string
    field :quote_suffix, :string

    field :page_number, :integer

    field :stream_kind, Ecto.Enum, values: @stream_kinds
    field :stream_language, :string
    field :stream_disposition, {:array, :string}
    field :stream_channels, :integer
    field :stream_ordinal, :integer

    field :derivation_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc """
  The closed set of selector types (§8.3). A new capability arrives as a new type.
  """
  @spec selector_types() :: [atom()]
  def selector_types, do: @selector_types

  @doc """
  The entity kinds a selector type may address (§8.5).

  Spatial, page and track selectors address only carriers: a manifestation, item or
  digital item. A temporal or spatiotemporal selector may also target an address, which
  the database accepts only where that address is a track.
  """
  @spec valid_levels(atom()) :: [atom()]
  def valid_levels(selector_type), do: Map.fetch!(@levels, selector_type)

  @doc """
  The unit a selector counts in, which is the unit its extent is recorded in
  (§8.4).

  Spatial, text quote and track selectors have none.

  A text position carries its unit: the caller chooses between a word and a character
  (§8.5).
  """
  @spec unit(t()) :: atom() | nil
  def unit(%__MODULE__{selector_type: :temporal}), do: :millisecond
  def unit(%__MODULE__{selector_type: :spatiotemporal}), do: :millisecond
  def unit(%__MODULE__{selector_type: :page}), do: :page
  def unit(%__MODULE__{selector_type: :text_position, text_unit: text_unit}), do: text_unit
  def unit(%__MODULE__{selector_type: :spatial}), do: nil
  def unit(%__MODULE__{selector_type: :text_quote}), do: nil
  def unit(%__MODULE__{selector_type: :track}), do: nil

  @basis %{
    temporal: [:start_ms, :end_ms],
    spatial: [:x_percent, :y_percent, :width_percent, :height_percent],
    spatiotemporal: [:start_ms, :end_ms, :x_percent, :y_percent, :width_percent, :height_percent],
    text_position: [:text_unit, :start_offset, :end_offset],
    text_quote: [:quote_exact, :quote_prefix, :quote_suffix],
    page: [:page_number],
    track: [
      :stream_kind,
      :stream_language,
      :stream_disposition,
      :stream_channels,
      :stream_ordinal
    ]
  }

  @doc """
  The columns a selector type records its region in (§8.4).

  The `*_columns_match_selector_type` constraints hold each group to all-or-none. A page
  selector has no `start_ms`; a null there would be a field carried by its omission, which
  [spec-07] §4.1 forbids.
  """
  @spec basis(atom()) :: [atom()]
  def basis(selector_type), do: Map.fetch!(@basis, selector_type)

  def changeset(address, attrs) do
    address
    |> cast(attrs, @castable)
    |> validate_required([:id, :target_id, :target_kind, :selector_type])
    |> canonical_disposition()
    |> validate_level()
    |> check_constraint(:selector_type, name: :selector_type_must_be_known)
    |> check_constraint(:target_kind, name: :selector_is_valid_at_target_level)
    |> check_constraint(:selector_type, name: :temporal_columns_match_selector_type)
    |> check_constraint(:selector_type, name: :spatial_columns_match_selector_type)
    |> check_constraint(:selector_type, name: :text_position_columns_match_selector_type)
    |> check_constraint(:selector_type, name: :text_quote_columns_match_selector_type)
    |> check_constraint(:selector_type, name: :page_columns_match_selector_type)
    |> check_constraint(:text_unit, name: :text_unit_must_be_known)
    |> check_constraint(:end_ms, name: :temporal_range_is_ordered)
    |> check_constraint(:end_offset, name: :text_range_is_ordered)
    |> check_constraint(:width_percent, name: :spatial_region_lies_within_the_frame)
    |> check_constraint(:page_number, name: :page_number_is_positive)
    |> check_constraint(:quote_prefix, name: :quote_context_accompanies_a_quote)
    |> check_constraint(:selector_type, name: :track_columns_match_selector_type)
    |> check_constraint(:stream_kind, name: :stream_kind_must_be_known)
    |> check_constraint(:stream_ordinal, name: :stream_ordinal_is_positive)
    |> check_constraint(:stream_channels, name: :stream_channels_is_positive)
    |> check_constraint(:target_id, name: :address_targets_a_track)
    |> unique_constraint([:target_id, :stream_kind], name: :addresses_one_per_stream_index)
    |> foreign_key_constraint(:id)
    |> foreign_key_constraint(:target_id)
    |> foreign_key_constraint(:derivation_id)
  end

  # A disposition is a set of flags. Stored sorted and without repeats, one set
  # has one representation, which the one-address-per-stream index relies on.
  defp canonical_disposition(changeset) do
    case get_change(changeset, :stream_disposition) do
      nil -> changeset
      flags -> put_change(changeset, :stream_disposition, flags |> Enum.uniq() |> Enum.sort())
    end
  end

  defp validate_level(changeset) do
    selector_type = get_field(changeset, :selector_type)
    target_kind = get_field(changeset, :target_kind)

    cond do
      is_nil(selector_type) or is_nil(target_kind) ->
        changeset

      target_kind in valid_levels(selector_type) ->
        changeset

      true ->
        add_error(
          changeset,
          :target_kind,
          "a #{selector_type} selector is not valid against a #{target_kind}",
          validation: :level
        )
    end
  end
end
