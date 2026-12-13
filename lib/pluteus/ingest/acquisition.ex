defmodule Pluteus.Ingest.Acquisition do
  @moduledoc """
  A file between arriving and being placed (spec-04 §4.2).

  It belongs to the custody layer. Until placement nothing in the catalog can
  hold it: an asset must realize a digital item, which must carry a
  manifestation, which must embody an expression of a work. Its identifier is
  minted here and becomes the placed asset's, and its location derives from
  that identifier alone.

  The record outlives placement. The inbox path and the probe output are
  provenance, and what placement concluded from them stays inspectable.

  States run `recorded`, `stored`, `identified`, `placed`. A record whose file
  left the inbox by other means before it was moved is `vanished`, which is
  recorded as a finding and never proceeds.

  A file adopted in a library root (spec-04 §4.8) names its root, and its inbox path
  is its path relative to the root: the same evidence an inbox path is, about where
  the household or the tool maintaining the root filed it. Its location is that path
  in the root, and its bytes are measured where they lie, so its record begins
  `stored`. `inbox_released_at` is set once the root no longer holds the file this
  record is of, which is when another tool replaced it (§4.9).

  A library file can go: `missing_since` says since when nothing has been at its path,
  and is cleared when it comes back or turns up at another. A placed acquisition whose
  holding a later file has taken over is `superseded`: it keeps the digital item it was
  placed under, as the record of what arrived, and is no longer the file carrying it.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.DigitalItem

  @states ~w(recorded stored identified placed vanished superseded)a
  @essences ~w(lossy lossless unknown not_applicable)a
  @media_classes ~w(companion audio video image text package software)a

  @doc """
  Every essence a holding's bytes may be recorded as (spec-04 §5.2).
  """
  @spec essences() :: [atom()]
  def essences, do: @essences

  @doc """
  Every broad class a holding may be placed under (spec-04 §5.3).
  """
  @spec media_classes() :: [atom()]
  def media_classes, do: @media_classes

  @primary_key {:id, UUIDv7, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "acquisitions" do
    # The library root the file was adopted in, or nil for one taken from the inbox.
    field :root, :string
    field :inbox_path, :string
    field :inbox_directory, :string
    field :location, :string
    field :state, Ecto.Enum, values: @states
    field :inbox_released_at, :utc_datetime_usec
    field :missing_since, :utc_datetime_usec

    field :size, :integer
    field :digest, :string
    field :digest_algorithm, :string

    # The file's modification time in seconds when it was measured, for a file adopted
    # in a library root: with the size, what §4.9 recognizes it by on the next pass.
    field :mtime, :integer

    field :format, :string
    field :probe, :map
    field :streams, {:array, :map}
    field :essence, Ecto.Enum, values: @essences
    field :media_class, Ecto.Enum, values: @media_classes
    field :companion_kind, :string
    field :container_tags, :map

    # What §6.3's evidence decided the holding is, read while the file was still in the
    # inbox beside the documents that say so. A file nothing decides is not taken, so a
    # placed acquisition always carries one.
    field :category, :string

    # How long a recording's sound plays once decoded (spec-04 §5.4), beside the length its
    # probe states. Nil until it has been played through.
    field :decoded_ms, :integer

    belongs_to :digital_item, DigitalItem

    # What placement read from the stored bytes just before writing the holding.
    # Never persisted: the measured fields above are the record's.
    field :measurement, :any, virtual: true

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc """
  The record written before any byte moves: the minted identifier, where the
  file arrived and where its bytes will lie.
  """
  def recorded_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:id, :inbox_path, :location])
    |> validate_required([:id, :inbox_path, :location])
    |> put_change(:state, :recorded)
    |> put_change(:inbox_directory, directory(attrs[:inbox_path]))
    |> unique_constraint(:inbox_path, name: :acquisitions_one_in_progress_per_path_index)
    |> unique_constraint(:location)
  end

  @doc """
  The record of a file adopted where it lies in a library root (spec-04 §4.8): the
  minted identifier, the root, the path within it, which is also where its bytes are,
  and the size, digest and modification time measured from them.
  """
  def adopted_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:id, :root, :inbox_path, :location, :size, :digest, :digest_algorithm, :mtime])
    |> validate_required([
      :id,
      :root,
      :inbox_path,
      :location,
      :size,
      :digest,
      :digest_algorithm,
      :mtime
    ])
    |> put_change(:state, :stored)
    |> put_change(:inbox_directory, directory(attrs[:inbox_path]))
    |> unique_constraint(:inbox_path, name: :acquisitions_one_in_progress_per_path_index)
    |> unique_constraint(:location)
    |> check_constraint(:mtime, name: :a_library_acquisition_records_its_modification_time)
  end

  def stored_changeset(acquisition, measured) do
    acquisition
    |> cast(measured, [:size, :digest, :digest_algorithm])
    |> validate_required([:size, :digest, :digest_algorithm])
    |> put_change(:state, :stored)
    |> check_constraint(:state, name: :measured_once_stored)
  end

  @doc """
  What reading the bytes established about them, as examination answers it.
  """
  @spec read_fields() :: [atom()]
  def read_fields,
    do: ~w(format probe streams essence media_class companion_kind container_tags)a

  @doc """
  What reading the bytes established, before the deployment has taken them.

  A file the category of which nothing states is left where it lies (spec-04 §6.3), and
  what was read from it is kept so that looking again costs the evidence around it rather
  than the bytes: what a document beside it says can change between one pass and the next,
  and what the bytes are cannot.
  """
  def examined_changeset(acquisition, identified) do
    acquisition
    |> cast(identified, [
      :format,
      :probe,
      :streams,
      :essence,
      :media_class,
      :companion_kind,
      :container_tags
    ])
    |> validate_required([:format, :essence, :media_class])
  end

  def identified_changeset(acquisition, identified) do
    acquisition
    |> cast(identified, [
      :format,
      :probe,
      :streams,
      :essence,
      :media_class,
      :companion_kind,
      :container_tags,
      :category
    ])
    |> validate_required([:format, :essence, :media_class, :container_tags, :category])
    |> put_change(:state, :identified)
    |> check_constraint(:state, name: :identified_before_placed)
    |> check_constraint(:media_class, name: :a_companion_names_its_kind)
  end

  def placed_changeset(acquisition, digital_item_id) do
    acquisition
    |> change(state: :placed, digital_item_id: digital_item_id)
    |> check_constraint(:state, name: :placed_under_a_digital_item)
  end

  @doc """
  How long a recording's sound plays, once it has been played through (spec-04 §5.4).
  """
  def played_changeset(%__MODULE__{media_class: :audio} = acquisition, decoded_ms) do
    acquisition
    |> change(decoded_ms: decoded_ms)
    |> check_constraint(:decoded_ms, name: :decoded_length_is_not_negative)
  end

  @doc """
  A library file found at no path in any mounted root (spec-04 §4.9). A record already
  missing keeps the moment it was first found so.
  """
  def missing_changeset(%__MODULE__{missing_since: nil} = acquisition, now) do
    acquisition
    |> change(missing_since: now)
    |> check_constraint(:missing_since, name: :only_a_library_file_goes_missing)
  end

  def missing_changeset(%__MODULE__{} = acquisition, _now), do: change(acquisition)

  @doc """
  A library file at its recorded path again, with the size and modification time it
  was recorded with.
  """
  def returned_changeset(acquisition), do: change(acquisition, missing_since: nil)

  @doc """
  A library file found, with the bytes it was recorded with, at another path, in its
  own root or another.
  """
  def moved_changeset(acquisition, %{root: root, inbox_path: path, mtime: mtime}) do
    acquisition
    |> change(
      root: root,
      inbox_path: path,
      inbox_directory: directory(path),
      location: Pluteus.Storage.library_location(root, path),
      mtime: mtime,
      missing_since: nil
    )
    |> unique_constraint(:inbox_path, name: :acquisitions_one_in_progress_per_path_index)
    |> unique_constraint(:location)
  end

  @doc """
  The path no longer holds this record's file: a different file is there now, or the
  file went before it was placed. A record released while still at its path is
  released as missing from it.
  """
  def released_changeset(acquisition, now) do
    acquisition
    |> change(inbox_released_at: now, missing_since: acquisition.missing_since || now)
    |> check_constraint(:missing_since, name: :only_a_library_file_goes_missing)
  end

  @doc """
  A placed library acquisition whose holding a later file now carries (spec-04 §4.9).
  """
  def superseded_changeset(%__MODULE__{state: :placed} = acquisition, now) do
    acquisition
    |> change(state: :superseded, inbox_released_at: acquisition.inbox_released_at || now)
    |> check_constraint(:state, name: :placed_under_a_digital_item)
  end

  @doc """
  The inbox directory of a path, which is the only evidence tying an untagged
  companion to what it describes (spec-04 §4.6). A file at the inbox root has
  the root, `"."`, as its directory.
  """
  @spec directory(String.t() | nil) :: String.t() | nil
  def directory(nil), do: nil
  def directory(inbox_path), do: Path.dirname(inbox_path)
end
