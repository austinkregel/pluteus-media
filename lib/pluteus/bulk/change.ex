defmodule Pluteus.Bulk.Change do
  @moduledoc """
  A change made to several holdings at once from a browse surface, kept so it can be
  undone from there later (`Pluteus.Bulk.undo/2`).

  `said` is what the change said of them all: the field and the value, a date as stated or
  the name an agent was credited under. `fields` holds one entry for each field the change
  wrote, saying what the household said of it before and what the change left it saying,
  in the form `Pluteus.Listening.Corrections.household_said/3` answers. `address` is the
  surface it was made from. Undoing it records who undid it and when, and a change is
  undone once.
  """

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
