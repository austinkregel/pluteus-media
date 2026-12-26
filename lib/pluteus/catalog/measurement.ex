defmodule Pluteus.Catalog.Measurement do
  @moduledoc "What was read from the bytes at one location: their size, digest and format."

  @enforce_keys [:location, :size, :digest, :digest_algorithm, :format]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          location: String.t(),
          size: non_neg_integer(),
          digest: String.t() | nil,
          digest_algorithm: String.t() | nil,
          format: String.t()
        }
end
