defmodule PluteusWeb.SubsonicController do
  @moduledoc "The OpenSubsonic surface, dispatching on the endpoint named in the path."

  use PluteusWeb, :controller

  alias Pluteus.Authorization
  alias PluteusWeb.Subsonic.Browse
  alias PluteusWeb.Subsonic.Lists
  alias PluteusWeb.Subsonic.Own
  alias PluteusWeb.Subsonic.Response
  alias PluteusWeb.Subsonic.Retrieval
  alias PluteusWeb.Subsonic.Scanning
  alias PluteusWeb.Subsonic.Similar

  @extensions [
    %{"name" => "apiKeyAuthentication", "versions" => [1]},
    %{"name" => "formPost", "versions" => [1]},
    %{"name" => "songLyrics", "versions" => [1]},
    %{"name" => "indexBasedQueue", "versions" => [1]},
    %{"name" => "topSongsByArtistId", "versions" => [1]},
    %{"name" => "playbackReport", "versions" => [1]},
    %{"name" => "sonicSimilarity", "versions" => [1]}
  ]

  @doc "The extensions `getOpenSubsonicExtensions` advertises."
  @spec extensions() :: [map()]
  def extensions, do: @extensions

  @surfaces [Browse, Lists, Retrieval, Own, Scanning, Similar]

  @doc "The surfaces whose endpoints carry a grant."
  @spec surfaces() :: [module()]
  def surfaces, do: @surfaces

  @doc "The endpoints answerable with nothing granted."
  @spec ungranted() :: [String.t()]
  def ungranted, do: ~w(ping getLicense getOpenSubsonicExtensions tokenInfo)

  @doc "Every endpoint provided."
  @spec endpoints() :: [String.t()]
  def endpoints, do: ungranted() ++ Enum.flat_map(@surfaces, & &1.endpoints())

  def dispatch(conn, %{"endpoint" => endpoint}) do
    endpoint = String.replace_suffix(endpoint, ".view", "")

    case Enum.find(@surfaces, &(endpoint in &1.endpoints())) do
      nil -> handle(endpoint, conn)
      surface -> permitted(conn, surface, endpoint)
    end
  end

  defp permitted(conn, surface, endpoint) do
    credential = conn.assigns.credential

    case Enum.reject(surface.operations(endpoint), &Authorization.granted?(credential, &1)) do
      [] ->
        surface.handle(endpoint, conn)

      [refused | _rest] ->
        Response.error(conn, 50, "This credential does not grant #{refused}")
    end
  end

  defp handle("ping", conn), do: Response.ok(conn, nil, %{})

  defp handle("getLicense", conn),
    do: Response.ok(conn, "license", %{"valid" => true})

  defp handle("getOpenSubsonicExtensions", conn),
    do: Response.ok(conn, "openSubsonicExtensions", @extensions)

  defp handle("tokenInfo", conn),
    do: Response.ok(conn, "tokenInfo", %{"username" => conn.assigns.principal.username})

  defp handle(endpoint, conn),
    do: Response.error(conn, 0, "The endpoint #{endpoint} is not provided by this server")
end
