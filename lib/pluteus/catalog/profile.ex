defmodule Pluteus.Catalog.Profile do
  @moduledoc "The preferences resolution reads when choosing among the names a res carries."

  defstruct [:language, :assigner_id]

  @type t :: %__MODULE__{
          language: String.t() | nil,
          assigner_id: Ecto.UUID.t() | nil
        }
end
