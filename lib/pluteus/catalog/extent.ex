defmodule Pluteus.Catalog.Extent do
  @moduledoc "How much of something there is, in a unit its selectors address it by."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Res

  @units ~w(millisecond character word page)a

  @primary_key false
  @foreign_key_type UUIDv7
  schema "extents" do
    belongs_to :res, Res, define_field: false

    field :res_id, UUIDv7, primary_key: true
    field :unit, Ecto.Enum, values: @units, primary_key: true
    field :magnitude, :integer

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc "Every unit an extent may be recorded in."
  @spec units() :: [atom()]
  def units, do: @units

  def changeset(extent, attrs) do
    extent
    |> cast(attrs, [:res_id, :unit, :magnitude])
    |> validate_required([:res_id, :unit, :magnitude])
    |> check_constraint(:unit, name: :unit_must_be_known)
    |> check_constraint(:magnitude, name: :magnitude_is_positive)
    |> foreign_key_constraint(:res_id)
  end
end
