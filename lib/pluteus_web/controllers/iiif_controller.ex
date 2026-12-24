defmodule PluteusWeb.IiifController do
  @moduledoc "A tiled image, served under the IIIF image URL grammar."

  use PluteusWeb, :controller

  alias Pluteus.Catalog.Res
  alias Pluteus.Lifecycle
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Asset
  alias Pluteus.Presentation.Registry
  alias Pluteus.Presentation.Tiles
  alias PluteusWeb.Native
  alias PluteusWeb.Problem

  def information(conn, %{"id" => id}) do
    with {:ok, subject_id} <- subject(conn, id),
         %Asset{} = pyramid <- held(subject_id) do
      {:ok, served} = Presentation.serve(pyramid)
      {:ok, document} = Tiles.information(served.location, identifier(conn, id))

      json(conn, document)
    else
      {:error, answer} -> answer.(conn)
      nil -> awaited(conn, id)
    end
  end

  def tile(conn, %{"id" => id, "region" => region, "size" => size} = params) do
    with {:ok, subject_id} <- subject(conn, id),
         %Asset{} = pyramid <- held(subject_id),
         {:ok, path} <- within(region, size, params) do
      {:ok, served} = Presentation.serve(pyramid)

      case Tiles.entry(served.location, path, identifier(conn, id)) do
        {:ok, bytes, media_type} ->
          conn
          |> put_resp_header("presentation-profile", profile())
          |> put_resp_content_type(media_type, nil)
          |> send_resp(200, bytes)

        {:error, :no_such_tile} ->
          Native.not_found(conn)
      end
    else
      {:error, answer} -> answer.(conn)
      nil -> awaited(conn, id)
      :error -> refused(conn)
    end
  end

  defp subject(conn, id) do
    kind = conn.assigns.kind

    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> live(uuid, kind)
      :error -> {:error, &Native.not_found(&1)}
    end
  end

  defp live(uuid, kind) do
    case Lifecycle.state(uuid) do
      {:live, %Res{kind: ^kind}} ->
        {:ok, uuid}

      {:recycled, %Res{kind: ^kind}, recycling} ->
        {:error, &gone(&1, "recycled", %{restorable_until: iso(recycling.purge_after)})}

      {:purged, %Res{kind: ^kind}, tombstone} ->
        {:error, &gone(&1, "purged", %{purged_at: iso(tombstone.purged_at)})}

      _absent ->
        {:error, &Native.not_found(&1)}
    end
  end

  defp held(subject_id), do: Presentation.get(subject_id, profile())

  defp awaited(conn, id) do
    {:ok, subject_id} = Ecto.UUID.cast(id)
    conn = put_resp_header(conn, "presentation-profile", profile())

    case Presentation.ask(subject_id, profile()) do
      :queued -> send_resp(conn, 202, "")
      :nothing_to_generate -> send_resp(conn, 204, "")
      :attempted_failed -> send_resp(conn, 204, "")
    end
  end

  defp within(region, size, params) do
    rotation = Map.get(params, "rotation", "0")
    quality = Map.get(params, "quality", "default.jpg")

    if rotation == "0" and quality == "default.jpg" do
      {:ok, Path.join([translated(region), size, rotation, quality])}
    else
      :error
    end
  end

  defp translated("percent:" <> _rest = region), do: Tiles.pct(region)
  defp translated(region), do: region

  defp identifier(conn, id) do
    path = Map.fetch!(Native.paths(), conn.assigns.kind)

    Path.join([PluteusWeb.Endpoint.url(), path, id, "iiif"])
  end

  defp profile, do: Map.fetch!(Registry.tiling(), "name")

  defp refused(conn) do
    Problem.send(conn, 400, %{
      type: Problem.type("tile-refused"),
      title: "tile refused",
      detail:
        "this pyramid offers rotation 0 and quality default.jpg, as its information " <>
          "document states"
    })
  end

  defp gone(conn, type, fields) do
    Problem.send(conn, 410, Map.merge(%{type: Problem.type(type), title: type}, fields))
  end

  defp iso(at), do: DateTime.to_iso8601(at)
end
