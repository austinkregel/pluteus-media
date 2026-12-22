defmodule Pluteus.Analysis.Source do
  @moduledoc "The digital item whose master a manifestation's analysis reads."

  use Ecto.Schema

  @primary_key {:manifestation_id, UUIDv7, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "analysis_sources" do
    field :digital_item_id, UUIDv7
    field :named_by, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
