defmodule PluteusWeb.Subsonic.Surface do
  @moduledoc "One group of OpenSubsonic endpoints: which they are and how to answer them."

  @doc "Every endpoint this surface answers."
  @callback endpoints() :: [String.t()]

  @doc "Every operation a credential must hold to reach one of them."
  @callback operations(String.t()) :: [atom()]

  @doc "Answers one of them."
  @callback handle(String.t(), Plug.Conn.t()) :: Plug.Conn.t()
end
