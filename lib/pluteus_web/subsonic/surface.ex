defmodule PluteusWeb.Subsonic.Surface do
  @moduledoc """
  One group of OpenSubsonic endpoints: which they are, what each needs granted,
  and how to answer one.

  These callbacks are implemented by `Browse`, `Lists`, `Retrieval` and `Own`. A surface
  that omits `operations/1` gets a compile warning.

  `operations/1` is spec-06 §4.2's classification: what a credential must have been
  granted for this endpoint to be answered. It is a clause per endpoint group with no
  catch-all, so an endpoint nobody classified raises. A grant is checked on every request
  in `PluteusWeb.SubsonicController.dispatch/2` (spec-07 §3.4).

  The classification lives beside each surface's `endpoints/0`.
  """

  @doc """
  Every endpoint this surface answers.
  """
  @callback endpoints() :: [String.t()]

  @doc """
  Every operation a credential must hold to reach one of them.

  Conjunctive: the credential must hold all of them. An endpoint is classified by the
  widest operation it may perform, not by the parameters of a given call (§4.2).
  """
  @callback operations(String.t()) :: [atom()]

  @doc """
  Answers one of them.
  """
  @callback handle(String.t(), Plug.Conn.t()) :: Plug.Conn.t()
end
