defmodule PluteusWeb.StorageServiceControllerTest do
  @moduledoc "The paths a storage service speaks to."

  use PluteusWeb.ConnCase, async: false

  import Pluteus.PrincipalFixtures
  import Pluteus.StorageServiceFixtures

  alias Pluteus.Principals
  alias Pluteus.Repo

  @joining %{"name" => "nas", "version" => "1.0.0", "protocol" => 2, "roots" => ["music"]}
  @claiming %{"protocol" => 2, "roots" => ["music"]}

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
          {"/storage-service/claims", @claiming},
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
             |> asked(:post, "/storage-service/claims", @claiming)
             |> json_response(200)
  end

  defp part(key, lease, offset, bytes, headers \\ []) do
    digest = "sha-256=:#{Base.encode64(:crypto.hash(:sha256, bytes))}:"

    [
      {"authorization", "Bearer " <> key},
      {"content-type", "application/octet-stream"},
      {"content-digest", digest} | headers
    ]
    |> Enum.reduce(build_conn(), fn {name, value}, conn -> put_req_header(conn, name, value) end)
    |> dispatch(@endpoint, :put, "/storage-service/leases/#{lease}/parts/#{offset}", bytes)
  end

  test "spec-11 §5.4 a part is refused unless it is held, in place, small enough and undamaged" do
    key = a_key()
    waiting = a_waiting_service!(["music"], key)
    lease = Ecto.UUID.generate()
    assert waiting |> Map.fetch!(:approved_at) |> is_nil()
    assert key |> part(lease, 0, "x") |> refused(403)

    an_approved_service!(["music"], key)
    assert key |> part(lease, 0, "x") |> refused(409)
    assert key |> part("1", 0, "x") |> refused(400)
    assert key |> part(lease, "-1", "x") |> refused(400)
    assert key |> part(lease, "1x", "x") |> refused(400)
    assert key |> part(lease, 0, "x", [{"content-digest", "sha-256=:AA==:"}]) |> refused(400)
    assert key |> part(lease, 0, "x", [{"content-type", "text/plain"}]) |> refused(400)

    too_long = :binary.copy("x", 16 * 1024 * 1024 + 1)
    assert key |> part(lease, 0, too_long) |> refused(413)
  end

  test "spec-11 §8.6 a sixth request is refused" do
    for _service <- 1..5, do: a_waiting_service!(["music"])
    assert a_key() |> asked(:put, "/storage-service", @joining) |> refused(429)
  end

  test "spec-11 §8.24 why a service last stopped is recorded, and stands until it stops again" do
    key = a_key()
    service = an_approved_service!(["music"], key)
    stop = %{"at" => "2026-12-30T20:56:02Z", "because" => "refused with 400 invalid-request"}

    assert key
           |> asked(:put, "/storage-service", Map.put(@joining, "stopped", stop))
           |> json_response(200)

    assert key |> asked(:put, "/storage-service", @joining) |> json_response(200)

    assert %{
             stopped_at: ~U[2026-12-30 20:56:02.000000Z],
             stopped_because: "refused with 400 invalid-request"
           } = Repo.reload!(service)
  end

  test "spec-11 §8.24 what is not a stop is refused and recorded nowhere" do
    key = a_key()
    service = an_approved_service!(["music"], key)
    stop = %{"at" => "2026-12-30T20:56:02Z", "because" => "why"}

    for wrong <- [
          nil,
          "why",
          %{},
          Map.delete(stop, "at"),
          Map.delete(stop, "because"),
          %{stop | "at" => 1_767_128_162},
          %{stop | "at" => "yesterday"},
          %{stop | "at" => ""},
          %{stop | "because" => ""},
          %{stop | "because" => "\e[2J"},
          %{stop | "because" => String.duplicate("x", 501)}
        ] do
      assert key
             |> asked(:put, "/storage-service", Map.put(@joining, "stopped", wrong))
             |> refused(400)
    end

    assert %{stopped_at: nil, stopped_because: nil} = Repo.reload!(service)
  end

  test "another protocol is refused, naming the one spoken" do
    key = a_key()
    an_approved_service!(["music"], key)

    for {method, path, body} <- [
          {:put, "/storage-service", %{@joining | "protocol" => 1}},
          {:post, "/storage-service/claims", Map.delete(@claiming, "protocol")}
        ] do
      assert %{"detail" => detail} = key |> asked(method, path, body) |> refused(400)
      assert detail =~ "2"
    end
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
          Map.delete(read, :digest),
          %{outcome: "sent", size: 1, mtime: 1},
          %{outcome: "sent", size: 1, mtime: 1, sent: 0},
          %{outcome: "unsendable"},
          %{outcome: "unsendable", error: ""},
          %{outcome: "unsendable", error: "\e[2J"},
          %{outcome: "unsendable", error: String.duplicate("x", 501)}
        ] do
      assert key |> asked(:post, at, body) |> refused(400)
    end

    assert key |> asked(:post, "/storage-service/leases/1/report", read) |> refused(400)
    assert key |> asked(:post, "/storage-service/leases", %{leases: ["1"]}) |> refused(400)
    assert key |> asked(:post, "/storage-service/leases", %{leases: "1"}) |> refused(400)

    assert key
           |> asked(:post, "/storage-service/claims", %{@claiming | "roots" => [1]})
           |> refused(400)

    assert key |> asked(:post, "/storage-service/claims", %{protocol: 2}) |> refused(400)
    assert key |> asked(:post, at, read) |> refused(409)
  end
end
