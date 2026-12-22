defmodule Pluteus.Lifecycle.Tombstone do
  @moduledoc "The record that a res existed and was purged."

  use Ecto.Schema

  alias Pluteus.Catalog.Res

  @primary_key {:res_id, UUIDv7, autogenerate: false}
  schema "tombstones" do
    field :kind, Ecto.Enum, values: Res.kinds()
    field :purged_at, :utc_datetime_usec
    field :purged_by, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
