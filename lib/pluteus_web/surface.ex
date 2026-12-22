defmodule PluteusWeb.Surface do
  @moduledoc "Which surface the interface is being rendered on, as the device declared it."

  @behaviour Plug

  import Plug.Conn

  alias PluteusWeb.Layouts

  @cookie "pluteus_surface"

  @age 94_608_000

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts), do: assign(conn, :distance, declared(conn))

  @doc "The distance this device declares, or nil where it has declared none."
  @spec declared(Plug.Conn.t()) :: String.t() | nil
  def declared(conn) do
    conn = fetch_cookies(conn)

    if conn.cookies[@cookie] in contexts(), do: conn.cookies[@cookie]
  end

  @doc "Redirects a device with no declared surface to the declaration page, with its path."
  @spec ask(Plug.Conn.t()) :: Plug.Conn.t()
  def ask(conn) do
    Phoenix.Controller.redirect(conn, to: "/surface?return_to=" <> going_to(conn))
  end

  defp going_to(%{request_path: path, query_string: ""}), do: URI.encode_www_form(path)

  defp going_to(%{request_path: path, query_string: query}),
    do: URI.encode_www_form(path <> "?" <> query)

  @doc "Records a device's declaration."
  @spec declare(Plug.Conn.t(), String.t()) :: Plug.Conn.t()
  def declare(conn, distance) when is_binary(distance) do
    true = distance in contexts()

    put_resp_cookie(conn, @cookie, distance,
      max_age: @age,
      same_site: "Lax",
      http_only: true
    )
  end

  @doc "Every distance a device may declare."
  @spec contexts() :: [String.t()]
  def contexts do
    {"distance", contexts} = Enum.find(Layouts.modifiers(), &(elem(&1, 0) == "distance"))

    contexts
  end

  @doc "The name of the cookie the declaration is recorded in."
  @spec cookie() :: String.t()
  def cookie, do: @cookie
end
