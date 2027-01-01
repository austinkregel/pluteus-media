defmodule Pluteus.Findings.Group do
  @moduledoc "Findings of one kind that share a cause."

  @enforce_keys [:kind, :key, :cause, :name, :count, :folders, :libraries, :inbox]
  defstruct [
    :kind,
    :key,
    :cause,
    :name,
    :count,
    :folders,
    :libraries,
    :inbox,
    :seasons,
    :first_at,
    :last_at,
    :set_aside_at,
    :set_aside_by
  ]

  @typedoc "What a group's findings share."
  @type cause ::
          :format
          | :extension
          | :picture_of_a_book
          | :picture_of_no_book
          | :series
          | :folder
          | :library
          | :inbox
          | :scheme
          | :joined
          | :stage
          | :corpus
          | :kind
          | :unread

  @type t :: %__MODULE__{
          kind: String.t(),
          key: String.t(),
          cause: cause(),
          name: String.t(),
          count: pos_integer(),
          folders: non_neg_integer(),
          libraries: [String.t()],
          inbox: boolean(),
          seasons: non_neg_integer(),
          first_at: DateTime.t(),
          last_at: DateTime.t(),
          set_aside_at: DateTime.t() | nil,
          set_aside_by: Ecto.UUID.t() | nil
        }
end
