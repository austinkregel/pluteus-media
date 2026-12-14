defmodule PluteusWeb.Declared do
  @moduledoc """
  Asks which surface this is before anything renders.

  The surface is declared, never inferred. Where no declaration exists, the deployment
  asks. A rendered surface is not served to a device that has not declared what it is.

  This plug sits on the pipeline that answers only HTML. It is not on the pipeline where
  the same URI answers a representation: a JSON client is not a surface and is not
  redirected.
  """

  @behaviour Plug

  import Plug.Conn, only: [halt: 1]

  alias PluteusWeb.Surface

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%{assigns: %{distance: nil}} = conn, _opts), do: conn |> Surface.ask() |> halt()

  @impl Plug
  def call(conn, _opts), do: conn
end
