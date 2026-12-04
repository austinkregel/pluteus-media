defmodule Pluteus.Library.Sighting do
  @moduledoc """
  What a library root last looked like for one file not yet adopted, or for one that
  changed at a recorded path (spec-04 §4.7, §4.9).

  The settle rule is the inbox's: a file is settled once the same size and
  modification time have been seen for the settle interval. A tool filing a file into
  a root may still be writing it, and a replacement half written is not yet the file
  that replaces anything.
  """

  use Ecto.Schema

  @primary_key false
  schema "library_sightings" do
    field :root, :string, primary_key: true
    field :path, :string, primary_key: true
    field :size, :integer
    field :mtime, :integer
    field :seen_at, :utc_datetime_usec
  end

  @type t :: %__MODULE__{}
end
