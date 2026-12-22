defmodule Pluteus.Catalog.ExpressionChoice do
  @moduledoc "The expression a principal chose for a work."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Work
  alias Pluteus.Principals.Principal

  @primary_key false
  @foreign_key_type UUIDv7
  schema "principal_expression_choices" do
    belongs_to :principal, Principal, primary_key: true, type: UUIDv7
    belongs_to :work, Work, primary_key: true, type: UUIDv7
    belongs_to :expression, Expression, define_field: false

    field :expression_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  def changeset(choice, attrs) do
    choice
    |> cast(attrs, [:principal_id, :work_id, :expression_id])
    |> validate_required([:principal_id, :work_id, :expression_id])
    |> unique_constraint([:principal_id, :work_id],
      name: :principal_expression_choices_pkey
    )
    |> foreign_key_constraint(:principal_id)
    |> foreign_key_constraint(:work_id)
    |> foreign_key_constraint(:expression_id)
  end
end
