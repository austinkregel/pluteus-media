defmodule Pluteus.Ingest.SayKind.Run do
  @moduledoc "One kind a person said of a list of files."

  use Ecto.Schema

  alias Pluteus.Principals.Principal

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "said_runs" do
    field :kind, :string
    field :total, :integer
    field :stopped_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec

    belongs_to :principal, Principal

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
