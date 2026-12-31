defmodule Pluteus.StorageServices.Reading do
  @moduledoc "One kind of work on a library file: wanted, leased to a storage service, arrived, or not done by one."

  use Ecto.Schema

  alias Pluteus.Catalog.Asset
  alias Pluteus.StorageServices.Service

  @kinds ~w(digest audio)a
  @outcomes ~w(changed missing unreadable another_file unsendable another_sound)a

  @type kind :: :digest | :audio

  @primary_key false
  @foreign_key_type UUIDv7
  schema "storage_readings" do
    belongs_to :asset, Asset, primary_key: true, type: UUIDv7
    field :kind, Ecto.Enum, values: @kinds, primary_key: true
    belongs_to :service, Service, type: UUIDv7

    field :asked_at, :utc_datetime_usec
    field :lease, Ecto.UUID
    field :leased_until, :utc_datetime_usec
    field :outcome, Ecto.Enum, values: @outcomes
    field :error, :string
    field :finished_at, :utc_datetime_usec
    field :arrived_at, :utc_datetime_usec
    field :sent, :integer

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}
end
