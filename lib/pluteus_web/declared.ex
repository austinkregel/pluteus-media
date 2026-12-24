defmodule PluteusWeb.Declared do
  @moduledoc "Asks which surface a device is before anything renders."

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
