defmodule Pluteus.StorageServices.Reading do
  @moduledoc "One library file asked for, leased to a storage service, or not read by one."

  use Ecto.Schema

  alias Pluteus.Catalog.Asset
  alias Pluteus.StorageServices.Service

  @outcomes ~w(changed missing unreadable another_file)a

  @primary_key false
  @foreign_key_type UUIDv7
  schema "storage_readings" do
    belongs_to :asset, Asset, primary_key: true, type: UUIDv7
    belongs_to :service, Service, type: UUIDv7

    field :asked_at, :utc_datetime_usec
    field :lease, Ecto.UUID
    field :leased_until, :utc_datetime_usec
    field :outcome, Ecto.Enum, values: @outcomes
    field :error, :string
    field :finished_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
