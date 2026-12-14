defmodule PluteusWeb.Surface do
  @moduledoc """
  Which surface the interface is being rendered on (spec-10 §4.4).

  §4.4 requires a surface be declared, forbids inferring one, and leaves it undetermined
  where the device has declared none.

  The declaration belongs to the device. It is a cookie in the browser profile, which the
  server reads before anything is rendered.

  A cookie carrying a context `distance` does not declare leaves the surface undetermined.
  """

  @behaviour Plug

  import Plug.Conn

  alias PluteusWeb.Layouts

  @cookie "pluteus_surface"

  # Cookie lifetime in seconds: three years.
  @age 94_608_000

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts), do: assign(conn, :distance, declared(conn))

  @doc """
  The distance this device declares, or nil where it has declared none.
  """
  @spec declared(Plug.Conn.t()) :: String.t() | nil
  def declared(conn) do
    conn = fetch_cookies(conn)

    if conn.cookies[@cookie] in contexts(), do: conn.cookies[@cookie]
  end

  @doc """
  Sends a device that has declared no surface to declare one, carrying where it was going.

  Redirects a device with no declared surface to the declaration page, carrying the
  requested path. §4.4: "It does not choose."
  """
  @spec ask(Plug.Conn.t()) :: Plug.Conn.t()
  def ask(conn) do
    Phoenix.Controller.redirect(conn, to: "/surface?return_to=" <> going_to(conn))
  end

  defp going_to(%{request_path: path, query_string: ""}), do: URI.encode_www_form(path)

  defp going_to(%{request_path: path, query_string: query}),
    do: URI.encode_www_form(path <> "?" <> query)

  @doc """
  Records a device's declaration.
  """
  @spec declare(Plug.Conn.t(), String.t()) :: Plug.Conn.t()
  def declare(conn, distance) when is_binary(distance) do
    true = distance in contexts()

    put_resp_cookie(conn, @cookie, distance,
      max_age: @age,
      same_site: "Lax",
      http_only: true
    )
  end

  @doc """
  Every distance a device may declare, as A.1.6's modifier admits them.
  """
  @spec contexts() :: [String.t()]
  def contexts do
    {"distance", contexts} = Enum.find(Layouts.modifiers(), &(elem(&1, 0) == "distance"))

    contexts
  end

  @doc """
  The name of the cookie the declaration is recorded in.
  """
  @spec cookie() :: String.t()
  def cookie, do: @cookie
end
