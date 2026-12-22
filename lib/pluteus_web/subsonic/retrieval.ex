defmodule PluteusWeb.Subsonic.Retrieval do
  @moduledoc "The `stream` and `download` endpoints, serving a song's stored bytes."

  alias Pluteus.Music
  alias PluteusWeb.ContentController
  alias PluteusWeb.Subsonic.Request
  alias PluteusWeb.Subsonic.Response

  @endpoints ~w(stream download)

  @behaviour PluteusWeb.Subsonic.Surface

  @impl true
  @spec endpoints() :: [String.t()]
  def endpoints, do: @endpoints

  @impl true
  @spec operations(String.t()) :: [atom()]
  def operations(endpoint) when endpoint in @endpoints, do: [:stream]

  @impl true
  @spec handle(String.t(), Plug.Conn.t()) :: Plug.Conn.t()
  def handle(endpoint, conn) do
    with {:ok, id} <- Request.id(conn, "id"),
         {:ok, song} <- song(conn, id),
         {:ok, asset} <- asset(endpoint, song) do
      ContentController.serve(conn, asset)
    else
      {:error, code, message} -> Response.error(conn, code, message)
    end
  end

  defp song(conn, id) do
    case Music.song(id, Request.profile(conn)) do
      {song, _album} -> {:ok, song}
      nil -> Request.not_found(id)
    end
  end

  defp asset(_endpoint, %{extent: {_start, _end}}) do
    {:error, 0,
     "This song is cut from a release held in one file; serving it is a transcode, " <>
       "which this server does not yet provide"}
  end

  defp asset("stream", %{master: nil, id: id}),
    do: {:error, 0, "Song #{id} has no normalized master yet"}

  defp asset("stream", %{master: master}), do: {:ok, master}

  defp asset("download", %{original: nil, id: id}),
    do: {:error, 0, "Song #{id} holds no acquired original"}

  defp asset("download", %{original: original}), do: {:ok, original}
end
