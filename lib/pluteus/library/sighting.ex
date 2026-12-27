defmodule Pluteus.Library.Sighting do
  @moduledoc "What a library root last looked like for one file not yet adopted, or changed at a recorded path."

  use Ecto.Schema

  @primary_key false
  schema "library_sightings" do
    field :root, :string, primary_key: true
    field :path, :string, primary_key: true
    field :size, :integer
    field :mtime, :integer
    field :seen_at, :utc_datetime_usec
    field :ready, :boolean, default: false
  end

  @type t :: %__MODULE__{}
end
