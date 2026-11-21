defmodule Pluteus.Ingest.IssuerKey do
  @moduledoc """
  The name an issuer was grouped by, and the collective agent it names.

  A release's label created it (LRM-R7, spec-01 Annex A §A.1), and a container names
  its label by name alone. The key is that name in normal form C, and it is unique, which
  is what makes every release one label issued find one agent and serializes two
  placements naming it.

  Apart from the artist keys: a label and an artist of the same name are not thereby one
  agent. Recorded by ingest, outside the catalog, so that renaming the label changes
  nothing about which releases find it.
  """

  use Ecto.Schema

  @primary_key {:key, :string, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "issuer_keys" do
    field :issuer_id, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
