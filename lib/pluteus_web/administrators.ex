defmodule PluteusWeb.Administrators do
  @moduledoc "Admits a request only from an Administrator."

  @behaviour Plug

  import Plug.Conn

  alias Pluteus.Principals.Principal
  alias PluteusWeb.Problem

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%{assigns: %{principal: %Principal{role: "administrator"}}} = conn, _opts), do: conn

  def call(conn, _opts) do
    conn
    |> Problem.send(403, %{
      type: Problem.type("not-permitted"),
      title: "not-permitted",
      detail: "an Administrator's page"
    })
    |> halt()
  end
end
