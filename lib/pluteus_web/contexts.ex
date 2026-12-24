defmodule PluteusWeb.Contexts do
  @moduledoc "The context modifiers a principal has chosen, for the document root to carry."

  @behaviour Plug

  import Plug.Conn

  alias Pluteus.Preferences
  alias Pluteus.Preferences.Registry
  alias Pluteus.Principals.Principal
  alias PluteusWeb.Layouts

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts), do: assign(conn, :contexts, held_by(conn.assigns[:principal]))

  @doc "The intent a principal holds for each stored modifier."
  @spec held_by(Principal.t() | nil) :: %{String.t() => String.t()}
  def held_by(nil), do: %{}

  def held_by(%Principal{id: id}) do
    held = Preferences.held_by(id)

    Map.new(stored(), &{&1, Map.fetch!(held, &1)})
  end

  @doc "The modifiers the preference store holds an intent for."
  @spec stored() :: [String.t()]
  def stored do
    keys = Registry.keys()

    for {modifier, _contexts} <- Layouts.modifiers(), modifier in keys, do: modifier
  end
end
