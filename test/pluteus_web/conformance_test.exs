defmodule PluteusWeb.ConformanceTest do
  @moduledoc "Recycled and restored entities over HTTP."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Lifecycle
  alias Pluteus.Principals

  setup %{conn: conn} do
    {:ok, principal} = Principals.create_principal(%{role: "member"})
    viewer = a_subject()
    {:ok, _} = Principals.bind_identity(principal.id, issuer(), viewer)
    {:ok, %{work: work, expression: expression}} = Catalog.create_work("The Dig")

    %{
      conn: signed_in_as(conn, viewer),
      viewer: viewer,
      principal: principal,
      work: work,
      expression: expression
    }
  end

  defp viewer(subject), do: signed_in_as(build_conn(), subject)

  describe "spec-01 §15.27 A recycled entity returns 410 with no-store and a type distinct from purged" do
    test "a live entity is served", %{conn: conn, work: work} do
      conn = get(conn, "/works/#{work.id}")

      assert %{"id" => id, "kind" => "work"} = json_response(conn, 200)
      assert id == work.id
    end

    test "a recycled one is gone, and must not be cached", %{
      conn: conn,
      work: work,
      principal: principal
    } do
      {:ok, recycling} = Lifecycle.recycle(work.id, principal.id)

      conn = get(conn, "/works/#{work.id}")

      assert conn.status == 410
      assert get_resp_header(conn, "cache-control") == ["no-store"]
      assert ["application/problem+json" <> _] = get_resp_header(conn, "content-type")

      body = Jason.decode!(conn.resp_body)
      assert String.ends_with?(body["type"], "/problems/recycled")
      assert body["status"] == 410
      assert body["restorable_until"] == DateTime.to_iso8601(recycling.purge_after)
    end

    test "a purged one is gone too, under a different problem type", %{
      conn: conn,
      work: work,
      principal: principal,
      viewer: viewer
    } do
      {:ok, recycling} = Lifecycle.recycle(work.id, principal.id)
      recycled = get(viewer(viewer), "/works/#{work.id}")

      {:ok, _} = Lifecycle.purge(recycling, DateTime.utc_now())
      purged = get(conn, "/works/#{work.id}")

      assert purged.status == 410
      assert String.ends_with?(Jason.decode!(purged.resp_body)["type"], "/problems/purged")

      refute Jason.decode!(purged.resp_body)["type"] ==
               Jason.decode!(recycled.resp_body)["type"]
    end

    test "and its permanence may be cached", %{conn: conn, work: work, principal: principal} do
      {:ok, recycling} = Lifecycle.recycle(work.id, principal.id)
      {:ok, _} = Lifecycle.purge(recycling, DateTime.utc_now())

      conn = get(conn, "/works/#{work.id}")

      assert get_resp_header(conn, "cache-control") == []
    end

    test "an identifier nothing ever held is not found, not gone", %{conn: conn} do
      conn = get(conn, "/works/#{UUIDv7.generate()}")

      assert conn.status == 404
    end

    test "an expression's identifier names no work", %{
      conn: conn,
      expression: expression,
      viewer: viewer
    } do
      assert get(conn, "/works/#{expression.id}").status == 404
      assert get(viewer(viewer), "/expressions/#{expression.id}").status == 200
    end
  end

  describe "spec-01 §15.28 A restored entity is reachable at its original identifier" do
    test "the work answers at the URI it always had", %{
      conn: conn,
      work: work,
      principal: principal,
      viewer: viewer
    } do
      {:ok, recycling} = Lifecycle.recycle(work.id, principal.id)
      assert get(viewer(viewer), "/works/#{work.id}").status == 410

      {:ok, _} = Lifecycle.restore(recycling.id)

      assert %{"id" => id} = json_response(get(conn, "/works/#{work.id}"), 200)
      assert id == work.id
    end

    test "and so does everything that went into the bin with it", %{
      conn: conn,
      work: work,
      expression: expression,
      principal: principal,
      viewer: viewer
    } do
      {:ok, recycling} = Lifecycle.recycle(work.id, principal.id)
      assert get(viewer(viewer), "/expressions/#{expression.id}").status == 410

      {:ok, _} = Lifecycle.restore(recycling.id)

      assert get(conn, "/expressions/#{expression.id}").status == 200
    end
  end

  describe "spec-01 §15.44 A part in the recycle bin leaves its position to another" do
    test "restoring it over the part there is refused, and the answer names that part", %{
      conn: conn,
      principal: principal,
      viewer: viewer
    } do
      {:ok, %{manifestation: series}} = Catalog.create_work("Pinwheel")
      {:ok, %{work: episode, manifestation: first}} = Catalog.create_work("Pilot")
      {:ok, %{manifestation: second}} = Catalog.create_work("Pilot, again")
      {:ok, _} = Catalog.add_manifestation_part(series.id, first.id, 1001)
      {:ok, recycling} = Lifecycle.recycle(episode.id, principal.id)
      {:ok, _} = Catalog.add_manifestation_part(series.id, second.id, 1001)

      answer = post(conn, "/recyclings/#{recycling.id}/restoration")

      assert answer.status == 422
      assert answer.resp_body =~ "position_taken"
      assert answer.resp_body =~ second.id
      assert get(viewer(viewer), "/works/#{episode.id}").status == 410
    end
  end
end
