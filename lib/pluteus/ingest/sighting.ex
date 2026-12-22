defmodule Pluteus.Ingest.Sighting do
  @moduledoc "What the inbox last looked like for one file not yet acquired."

  use Ecto.Schema

  @primary_key {:inbox_path, :string, autogenerate: false}
  schema "inbox_sightings" do
    field :size, :integer
    field :mtime, :integer
    field :seen_at, :utc_datetime_usec
  end

  @type t :: %__MODULE__{}
end
