defmodule Pluteus.Lifecycle.Tombstone do
  @moduledoc """
  The record that a res existed and was purged.

  §14.3 requires the identifier, the entity class and the time of purge to be
  kept indefinitely. The res row is kept alongside it, and the identifier stays taken as
  its primary key (§4.1).

  `purged_by` records the acting principal of a purge (spec-06 §6.2). A purge is not in the
  write feed (§14.2).
  """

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
