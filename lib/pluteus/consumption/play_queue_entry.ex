defmodule Pluteus.Consumption.PlayQueueEntry do
  @moduledoc """
  One place in a principal's play queue.

  `queued_from` is the grouping the entry came in with ([spec-10] §12.3). It is nil for an
  entry queued on its own.
  """

  use Ecto.Schema

  @primary_key false
  schema "play_queue_entries" do
    field :principal_id, UUIDv7, primary_key: true
    field :position, :integer, primary_key: true
    field :res_id, UUIDv7
    field :queued_from, UUIDv7
  end

  @type t :: %__MODULE__{}
end
