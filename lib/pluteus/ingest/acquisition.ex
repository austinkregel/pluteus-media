defmodule Pluteus.Ingest.Acquisition do
  @moduledoc "A file between arriving and being placed."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.DigitalItem

  @states ~w(recorded stored identified placed vanished superseded)a
  @essences ~w(lossy lossless unknown not_applicable)a
  @media_classes ~w(companion audio video image text package software)a

  @doc "Every essence a holding's bytes may be recorded as."
  @spec essences() :: [atom()]
  def essences, do: @essences

  @doc "Every broad class a holding may be placed under."
  @spec media_classes() :: [atom()]
  def media_classes, do: @media_classes

  @primary_key {:id, UUIDv7, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "acquisitions" do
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
    field :sample, :string

    field :mtime, :integer

    field :format, :string
    field :probe, :map
    field :streams, {:array, :map}
    field :essence, Ecto.Enum, values: @essences
    field :media_class, Ecto.Enum, values: @media_classes
    field :companion_kind, :string
    field :container_tags, :map

    field :category, :string

    field :said_kind, :string
    field :said_by, UUIDv7
    field :said_at, :utc_datetime_usec

    field :examined_among, :string

    field :decoded_ms, :integer

    belongs_to :digital_item, DigitalItem

    field :measurement, :any, virtual: true

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc "The record written before any byte moves."
  def recorded_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:id, :inbox_path, :location])
    |> validate_required([:id, :inbox_path, :location])
    |> put_change(:state, :recorded)
    |> put_change(:inbox_directory, directory(attrs[:inbox_path]))
    |> unique_constraint(:inbox_path, name: :acquisitions_one_in_progress_per_path_index)
    |> unique_constraint(:location)
  end

  @doc "The record of a file adopted where it lies in a library root."
  def adopted_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [
      :id,
      :root,
      :inbox_path,
      :location,
      :size,
      :sample,
      :digest,
      :digest_algorithm,
      :mtime,
      :said_kind,
      :said_by,
      :said_at
    ])
    |> validate_required([:id, :root, :inbox_path, :location, :size, :sample, :mtime])
    |> check_constraint(:digest, name: :measured_once_stored)
    |> check_constraint(:said_kind, name: :a_said_kind_is_attributed)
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

  @doc "What reading the bytes established about them."
  @spec read_fields() :: [atom()]
  def read_fields,
    do: ~w(format probe streams essence media_class companion_kind container_tags)a

  @doc "What reading the bytes established, before the category is decided."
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
      :category,
      :said_kind,
      :said_by,
      :said_at
    ])
    |> validate_required([:format, :essence, :media_class, :container_tags, :category])
    |> put_change(:state, :identified)
    |> check_constraint(:state, name: :identified_before_placed)
    |> check_constraint(:media_class, name: :a_companion_names_its_kind)
    |> check_constraint(:said_kind, name: :a_said_kind_is_attributed)
  end

  @doc "What a person said an acquisition not yet identified is."
  @spec said_changeset(t(), String.t(), Ecto.UUID.t(), DateTime.t()) :: Ecto.Changeset.t()
  def said_changeset(%__MODULE__{state: state} = acquisition, kind, principal_id, now)
      when state in [:recorded, :stored],
      do: change(acquisition, said_kind: kind, said_by: principal_id, said_at: now)

  def placed_changeset(acquisition, digital_item_id) do
    acquisition
    |> change(state: :placed, digital_item_id: digital_item_id)
    |> check_constraint(:state, name: :placed_under_a_digital_item)
  end

  @doc "How long a recording's sound plays, once it has been played through."
  def played_changeset(%__MODULE__{media_class: :audio} = acquisition, decoded_ms) do
    acquisition
    |> change(decoded_ms: decoded_ms)
    |> check_constraint(:decoded_ms, name: :decoded_length_is_not_negative)
  end

  @doc "A library file found at no path in any mounted root."
  def missing_changeset(%__MODULE__{missing_since: nil} = acquisition, now) do
    acquisition
    |> change(missing_since: now)
    |> check_constraint(:missing_since, name: :only_a_library_file_goes_missing)
  end

  def missing_changeset(%__MODULE__{} = acquisition, _now), do: change(acquisition)

  @doc "A library file at its recorded path again."
  def returned_changeset(acquisition), do: change(acquisition, missing_since: nil)

  @doc "A library file found, with the bytes it was recorded with, at another path."
  def moved_changeset(acquisition, %{root: root, inbox_path: path, mtime: mtime, sample: sample}) do
    acquisition
    |> change(
      root: root,
      inbox_path: path,
      inbox_directory: directory(path),
      location: Pluteus.Storage.library_location(root, path),
      mtime: mtime,
      sample: sample,
      missing_since: nil
    )
    |> unique_constraint(:inbox_path, name: :acquisitions_one_in_progress_per_path_index)
    |> unique_constraint(:location)
  end

  @doc "The path no longer holds this record's file."
  def released_changeset(acquisition, now) do
    acquisition
    |> change(inbox_released_at: now, missing_since: acquisition.missing_since || now)
    |> check_constraint(:missing_since, name: :only_a_library_file_goes_missing)
  end

  @doc "A placed library acquisition whose holding a later file now carries."
  def superseded_changeset(%__MODULE__{state: :placed} = acquisition, now) do
    acquisition
    |> change(state: :superseded, inbox_released_at: acquisition.inbox_released_at || now)
    |> check_constraint(:state, name: :placed_under_a_digital_item)
  end

  @doc "The inbox directory of a path."
  @spec directory(String.t() | nil) :: String.t() | nil
  def directory(nil), do: nil
  def directory(inbox_path), do: Path.dirname(inbox_path)
end
