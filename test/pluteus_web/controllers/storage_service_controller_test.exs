defmodule PluteusWeb.StorageServiceControllerTest do
  @moduledoc "The paths a storage service speaks to."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.PrincipalFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Principals

  @joining %{"name" => "nas", "version" => "1.0.0", "protocol" => 1, "roots" => ["music"]}

  defp asked(key, method, path, body) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> key)
    |> put_req_header("content-type", "application/json")
    |> dispatch(@endpoint, method, path, Jason.encode!(body))
  end

  defp refused(conn, status) do
    assert ["application/problem+json" <> _] = get_resp_header(conn, "content-type")
    conn |> response(status) |> Jason.decode!()
  end

  test "spec-11 §8.3 a service waits, is given nothing, and is told once it is approved" do
    key = a_key()

    assert %{"standing" => "waiting"} =
             key |> asked(:put, "/storage-service", @joining) |> json_response(200)

    for {path, body} <- [
          {"/storage-service/claims", %{roots: ["music"]}},
          {"/storage-service/leases", %{leases: []}},
          {"/storage-service/leases/#{Ecto.UUID.generate()}/report", %{outcome: "missing"}}
        ] do
      assert %{"type" => type} = key |> asked(:post, path, body) |> refused(403)
      assert type =~ "/problems/not-approved"
    end

    an_approved_service!(["music"], key)

    assert %{"standing" => "approved"} =
             key |> asked(:put, "/storage-service", @joining) |> json_response(200)

    assert %{"work" => [], "lease_seconds" => 120, "wait_seconds" => 60} =
             key
             |> asked(:post, "/storage-service/claims", %{roots: ["music"]})
             |> json_response(200)
  end

  test "spec-11 §8.6 a sixth request is refused" do
    for _service <- 1..5, do: a_waiting_service!(["music"])
    assert a_key() |> asked(:put, "/storage-service", @joining) |> refused(429)
  end

  test "another protocol is refused, naming the one spoken" do
    body = %{@joining | "protocol" => 2}

    assert %{"detail" => detail} =
             a_key() |> asked(:put, "/storage-service", body) |> refused(400)

    assert detail =~ "1"
  end

  test "spec-11 §8.18 nothing but a storage service's key is accepted" do
    subject = a_subject()
    {:ok, member} = Principals.create_principal(%{role: "member"})
    %{password: password} = an_app_password(member.id, "Feishin")

    no_key = put(build_conn(), "/storage-service", @joining)
    session = build_conn() |> signed_in_as(subject) |> put("/storage-service", @joining)
    app_password = asked(password, :put, "/storage-service", @joining)

    for conn <- [no_key, session, app_password], do: assert(refused(conn, 401))
  end

  test "spec-11 §8.18 a storage service's key is accepted at no other path" do
    key = a_key()
    an_approved_service!(["music"], key)

    for path <- ["/works", "/changes", "/findings", "/settings", "/devices"] do
      conn = asked(key, :get, path, %{})
      assert conn.status in [302, 401, 403], "#{path} answered #{conn.status}"
    end
  end

  test "spec-11 §6.2 what is not a report is refused" do
    key = a_key()
    an_approved_service!(["music"], key)
    at = "/storage-service/leases/#{Ecto.UUID.generate()}/report"
    sha = String.duplicate("a", 64)
    read = %{outcome: "read", size: 1, mtime: 1, sample: sha, digest: sha}

    for body <- [
          %{},
          %{outcome: "deleted"},
          %{outcome: "unreadable"},
          %{outcome: "unreadable", error: "<script>"},
          %{read | digest: "../../etc/passwd"},
          %{read | digest: String.upcase(sha)},
          %{read | size: "1"},
          %{read | mtime: nil},
          %{read | sample: %{}},
          Map.delete(read, :digest)
        ] do
      assert key |> asked(:post, at, body) |> refused(400)
    end

    assert key |> asked(:post, "/storage-service/leases/1/report", read) |> refused(400)
    assert key |> asked(:post, "/storage-service/leases", %{leases: ["1"]}) |> refused(400)
    assert key |> asked(:post, "/storage-service/leases", %{leases: "1"}) |> refused(400)
    assert key |> asked(:post, "/storage-service/claims", %{roots: [1]}) |> refused(400)
    assert key |> asked(:post, "/storage-service/claims", %{}) |> refused(400)
    assert key |> asked(:post, at, read) |> refused(409)
  end
end
