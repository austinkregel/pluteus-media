defmodule Pluteus.Bulk.Change do
  @moduledoc "A change made to several holdings at once, kept so it can be undone."

  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "bulk_changes" do
    field :made_by, UUIDv7
    field :address, :string
    field :said, :map
    field :fields, {:array, :map}
    field :undone_by, UUIDv7
    field :undone_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def made_changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:made_by, :address, :said, :fields])
    |> validate_required([:made_by, :address, :said, :fields])
    |> check_constraint(:fields, name: :a_change_wrote_something)
    |> foreign_key_constraint(:made_by)
  end

  def undone_changeset(change, attrs) do
    change
    |> cast(attrs, [:undone_by, :undone_at])
    |> validate_required([:undone_by, :undone_at])
    |> check_constraint(:undone_by, name: :an_undoing_is_attributed)
    |> foreign_key_constraint(:undone_by)
  end
end
