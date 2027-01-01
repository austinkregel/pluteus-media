defmodule Pluteus.Ingest.SayKind.SaidFile do
  @moduledoc "One file a kind was said of, and how it ended."

  use Ecto.Schema

  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.SayKind.Run

  @primary_key false
  @foreign_key_type UUIDv7
  schema "said_files" do
    field :position, :integer, primary_key: true
    field :describes, {:array, UUIDv7}
    field :said_at, :utc_datetime_usec
    field :outcome, Ecto.Enum, values: [:added, :refused, :left]
    field :reason, :string
    field :ended_at, :utc_datetime_usec

    belongs_to :run, Run, primary_key: true
    belongs_to :acquisition, Acquisition
    belongs_to :finding, Finding
  end

  @type t :: %__MODULE__{}
end
