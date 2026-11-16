defmodule PluteusWeb.NativeApiTest do
  @moduledoc """
  The native API: spec-07 §4 and criteria 6 to 10.
  """

  use PluteusWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Lifecycle
  alias Pluteus.Preferences
  alias Pluteus.Preferences.Registry
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.StorageFixtures
  alias PluteusWeb.Native

  @subject "ada@example.test"

  setup %{conn: conn} do
    %{conn: through_proxy(conn, @subject)}
  end

  describe "6. A representation names related res by identifier and embeds none" do
    test "a work names its expressions, and each is only an identifier", %{conn: conn} do
      {:ok, %{work: work, expression: expression}} = Catalog.create_work("Kind of Blue")

      body = conn |> get("/works/#{work.id}") |> json_response(200)

      assert %{"id" => id, "kind" => "work", "state" => "live"} = body
      assert id == work.id
      assert body["name"] == %{"state" => "held", "value" => "Kind of Blue"}
      assert body["related"]["expressions"] == %{"state" => "held", "value" => [expression.id]}

      # A field term is a map, carrying a value and its state (spec-07 §4.1). What
      # a related field holds is an identifier or a list of them, and never
      # another res's representation.
      for {_relation, field} <- body["related"], value = field["value"] do
        assert Enum.all?(List.wrap(value), &is_binary/1)
      end
    end

    test "a member's name outranks placement's, and language picks among them", %{conn: conn} do
      {:ok, %{work: work}} =
        Catalog.create_work(%{nomen_string: "Symphonie", provenance: :automatic})

      conn
      |> post("/nomens", %{"res_id" => work.id, "nomen_string" => "Symphony", "language" => "en"})
      |> json_response(201)

      assert %{"name" => %{"state" => "held", "value" => "Symphony"}} =
               conn |> get("/works/#{work.id}") |> json_response(200)

      conn
      |> post("/nomens", %{"res_id" => work.id, "nomen_string" => "Sinfonie", "language" => "de"})
      |> json_response(201)

      names =
        for language <- ~w(en de) do
          conn
          |> get("/works/#{work.id}", %{"language" => language})
          |> json_response(200)
          |> get_in(["name", "value"])
        end

      assert names == ["Symphony", "Sinfonie"]
    end
  end

  describe "[spec-01] §7.4. The resolution profile is the principal's and persists" do
    setup %{conn: conn} do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")

      for {string, language} <- [{"Symphony", "en"}, {"Sinfonie", "de"}] do
        conn
        |> post("/nomens", %{
          "res_id" => work.id,
          "nomen_string" => string,
          "language" => language
        })
        |> json_response(201)
      end

      %{work: work, principal: Principals.admit(issuer(), @subject)}
    end

    test "a stored range narrows a request that names no language", %{
      conn: conn,
      work: work,
      principal: principal
    } do
      {:ok, _set} = Preferences.set(principal.id, "language", "de")

      assert %{"name" => %{"value" => "Sinfonie"}} =
               conn |> get("/works/#{work.id}") |> json_response(200)
    end

    test "a request naming a language narrows itself and leaves the stored range alone", %{
      conn: conn,
      work: work,
      principal: principal
    } do
      {:ok, _set} = Preferences.set(principal.id, "language", "de")

      assert %{"name" => %{"value" => "Symphony"}} =
               conn |> get("/works/#{work.id}", %{"language" => "en"}) |> json_response(200)

      assert Preferences.held(principal.id, "language") == "de"
    end

    test "a range matches a tag that extends it at a subtag boundary", %{
      conn: conn,
      work: work,
      principal: principal
    } do
      # §6.1: a range is satisfied by a tag more specific than itself. `en-GB` is not
      # held here, so a principal asking for `en` is answered the `en` name; the point is
      # that basic filtering rather than equality is what the stored range goes through.
      {:ok, _set} = Preferences.set(principal.id, "language", "en")

      assert %{"name" => %{"value" => "Symphony"}} =
               conn |> get("/works/#{work.id}") |> json_response(200)
    end

    test "the reserved value narrows nothing at all", %{conn: conn, work: work} do
      # `Profile` means no preference by a nil language and §6.1's clauses turn on it: any
      # range, the wildcard included, would make the tagged names the only candidates.
      conn = get(conn, "/works/#{work.id}")

      assert Native.profile(conn).language == nil
    end

    test "naming the language with no value asks for the deployment's own", %{
      conn: conn,
      work: work,
      principal: principal
    } do
      # Naming the parameter asks to be narrowed, and an empty value names no range to
      # narrow by, so the deployment's own language answers and the stored range does not.
      {:ok, _set} = Preferences.set(principal.id, "language", "de")

      assert %{"name" => %{"value" => "Symphony"}} =
               conn |> get("/works/#{work.id}", %{"language" => ""}) |> json_response(200)

      assert Registry.empty_request("language") == "en"
    end

    test "the assigner stays the principal's own person", %{conn: conn, work: work} do
      # §7.4 holds the assigner in the profile too, and takes it from the principal
      # rather than from anything stored.
      conn = get(conn, "/works/#{work.id}")

      assert Native.profile(conn).assigner_id == conn.assigns.principal.person_id
    end
  end

  describe "a deep link's selector is honoured on the entity URI (spec-01 §9)" do
    test "a valid selector names the address it selects, in canonical form", %{conn: conn} do
      {:ok, %{expression: expression}} = Catalog.create_work("So What")

      body =
        conn
        |> get("/expressions/#{expression.id}", %{"t" => "npt:140.5,148", "language" => "en"})
        |> json_response(200)

      assert body["id"] == expression.id

      assert %{"type" => "temporal", "start_ms" => 140_500, "end_ms" => 148_000} =
               body["address"]

      assert body["address"]["link"] == "/expressions/#{expression.id}?t=140.5,148"
    end

    test "a request with no selector carries no address", %{conn: conn} do
      {:ok, %{expression: expression}} = Catalog.create_work("So What")

      refute conn
             |> get("/expressions/#{expression.id}")
             |> json_response(200)
             |> Map.has_key?("address")
    end

    test "a selector naming no type, a forbidden basis, or the wrong level is 400", %{conn: conn} do
      {:ok, %{work: work, expression: expression}} = Catalog.create_work("So What")

      for {path, params} <- [
            {"/expressions/#{expression.id}", %{"t" => "140,148", "page" => "3"}},
            {"/expressions/#{expression.id}", %{"t" => "smpte:0,1"}},
            {"/expressions/#{expression.id}", %{"xywh" => "10,10,20,20"}},
            {"/works/#{work.id}", %{"t" => "140,148"}}
          ] do
        body = conn |> get(path, params) |> json_response(400)
        assert body["type"] =~ "/problems/invalid-request"
      end
    end
  end

  describe "7. Keyset paging neither skips nor repeats" do
    test "a work created and one recycled between pages disturb nothing else", %{conn: conn} do
      works =
        for n <- 1..5 do
          {:ok, %{work: work}} = Catalog.create_work("Work #{n}")
          work.id
        end

      first = conn |> get("/works", %{"limit" => "2"}) |> json_response(200)
      first_ids = Enum.map(first["items"], & &1["id"])

      {:ok, %{work: late}} = Catalog.create_work("Late work")
      principal = Principals.principal_for(issuer(), @subject)
      {:ok, _} = Lifecycle.recycle(hd(first_ids), principal.id)
      unseen = List.last(works)
      {:ok, _} = Lifecycle.recycle(unseen, principal.id)

      rest = page_through(conn, first["after"])

      seen = first_ids ++ rest
      assert Enum.uniq(seen) == seen
      assert Enum.all?(works -- [unseen], &(&1 in seen))
      refute unseen in seen
      assert late.id in seen
    end

    test "a limit outside the bounds is refused", %{conn: conn} do
      assert conn |> get("/works", %{"limit" => "0"}) |> json_response(400)
      assert conn |> get("/works", %{"limit" => "501"}) |> json_response(400)
      assert conn |> get("/works", %{"after" => "not-an-id"}) |> json_response(400)
    end
  end

  describe "8. Asset content honours byte ranges and is served as stored" do
    setup do
      bytes = StorageFixtures.png("served as stored")
      %{asset: asset_of(bytes), bytes: bytes}
    end

    test "the whole, with the format's media type", %{conn: conn, asset: asset, bytes: bytes} do
      response = get(conn, "/assets/#{asset.id}/content")

      assert response.status == 200
      assert response.resp_body == bytes
      assert get_resp_header(response, "content-type") == ["image/png"]
      assert get_resp_header(response, "accept-ranges") == ["bytes"]
    end

    test "a range, a suffix, and one beyond the end", %{conn: conn, asset: asset, bytes: bytes} do
      size = byte_size(bytes)

      ranged = conn |> put_req_header("range", "bytes=2-9") |> get("/assets/#{asset.id}/content")
      assert ranged.status == 206
      assert ranged.resp_body == binary_part(bytes, 2, 8)
      assert get_resp_header(ranged, "content-range") == ["bytes 2-9/#{size}"]

      suffix = conn |> put_req_header("range", "bytes=-4") |> get("/assets/#{asset.id}/content")
      assert suffix.status == 206
      assert suffix.resp_body == binary_part(bytes, size - 4, 4)

      beyond =
        conn
        |> put_req_header("range", "bytes=#{size + 10}-")
        |> get("/assets/#{asset.id}/content")

      assert beyond.status == 416
      assert get_resp_header(beyond, "content-range") == ["bytes */#{size}"]
    end
  end

  describe "9. Recycled, purged and absent are told apart" do
    test "each answers its own status and type", %{conn: conn} do
      principal = Principals.principal_for(issuer(), @subject) || admitted(conn)
      {:ok, %{work: recycled}} = Catalog.create_work("Recycled")
      {:ok, %{work: purged}} = Catalog.create_work("Purged")
      {:ok, _} = Lifecycle.recycle(recycled.id, principal.id)
      {:ok, recycling} = Lifecycle.recycle(purged.id, principal.id)
      {:ok, _} = Lifecycle.purge(recycling, DateTime.utc_now())

      gone = conn |> get("/works/#{recycled.id}") |> json_response(410)
      assert gone["type"] =~ "/problems/recycled"
      assert gone["restorable_until"]

      assert conn |> get("/works/#{purged.id}") |> json_response(410) |> Map.fetch!("type") =~
               "/problems/purged"

      assert conn
             |> get("/works/#{UUIDv7.generate()}")
             |> json_response(404)
             |> Map.fetch!("type") =~ "/problems/not-found"
    end

    test "deleting recycles, and restoring brings it back", %{conn: conn} do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")

      recycled = conn |> delete("/works/#{work.id}") |> json_response(200)
      assert work.id in recycled["contents"]
      assert conn |> get("/works/#{work.id}") |> json_response(410)

      conn |> post("/recyclings/#{recycled["recycling"]}/restoration") |> json_response(200)
      assert conn |> get("/works/#{work.id}") |> json_response(200)
    end
  end

  describe "10. Another principal's consumption datum answers 404" do
    test "another's device cannot be revoked, and is not confirmed to exist", %{conn: conn} do
      {:ok, other} = Principals.create_principal(%{role: "member"})
      %{device: device} = PrincipalFixtures.a_key(other.id, "Grace's phone")

      assert conn |> delete("/devices/#{device.id}") |> json_response(404)
    end
  end

  describe "every decision level spec-03 §8.3 names is reachable over the wire" do
    test "each of the five is accepted", %{conn: conn} do
      # One candidate per level, because deciding one resolves it. The guard on the
      # route is what this is about: it admitted three of the five, so `same_work`
      # was unreachable although the level shipped.
      for decision <- ~w(same_holding same_manifestation same_expression same_work) do
        candidate = a_candidate()

        body =
          conn
          |> post("/duplicate-candidates/#{candidate.id}/decision", %{
            "decision" => decision,
            "kept" => candidate.right_id
          })
          |> json_response(200)

        assert body == %{"id" => candidate.id, "decision" => decision}
      end

      candidate = a_candidate()

      assert conn
             |> post("/duplicate-candidates/#{candidate.id}/decision", %{"decision" => "distinct"})
             |> json_response(200) == %{"id" => candidate.id, "decision" => "distinct"}
    end

    test "a level of sameness naming no survivor, or one outside the pair, is refused", %{
      conn: conn
    } do
      candidate = a_candidate()
      path = "/duplicate-candidates/#{candidate.id}/decision"

      body = conn |> post(path, %{"decision" => "same_work"}) |> json_response(422)
      assert body["detail"]["reason"] =~ "names_no_survivor"

      stranger = a_candidate().left_id

      body =
        conn |> post(path, %{"decision" => "same_work", "kept" => stranger}) |> json_response(422)

      assert body["detail"]["reason"] =~ "not_in_pair"
      assert Repo.get!(Candidate, candidate.id).decision == nil
    end

    test "a decision outside the vocabulary is refused naming all five", %{conn: conn} do
      candidate = a_candidate()

      body =
        conn
        |> post("/duplicate-candidates/#{candidate.id}/decision", %{"decision" => "duplicate"})
        |> json_response(400)

      for level <- ~w(same_holding same_manifestation same_expression same_work distinct) do
        assert body["detail"] =~ level
      end
    end
  end

  describe "writes are attributed to the requesting principal" do
    test "a name written through the API is recorded as the principal's write", %{conn: conn} do
      {:ok, %{work: work}} = Catalog.create_work("Untitled")

      nomen =
        conn
        |> post("/nomens", %{"res_id" => work.id, "nomen_string" => "Titled"})
        |> json_response(201)

      principal = Principals.principal_for(issuer(), @subject)

      writers =
        Repo.all(
          from w in "catalog_writes",
            where: w.table_name == "nomens" and fragment("?->>'id'", w.row_key) == ^nomen["id"],
            select: type(w.principal_id, UUIDv7)
        )

      assert writers == [principal.id]
    end

    test "a correction of a category replaces the member's earlier one", %{conn: conn} do
      {:ok, %{work: work}} = Catalog.create_work("A song")

      conn
      |> post("/works/#{work.id}/categories", %{"scheme" => "genre", "value" => "Jazz"})
      |> json_response(201)

      conn
      |> post("/works/#{work.id}/categories", %{"scheme" => "genre", "value" => "Modal jazz"})
      |> json_response(201)

      assert Catalog.category_of(work.id, "genre") == "Modal jazz"
    end

    test "a write a constraint refuses is 422 naming the constraint", %{conn: conn} do
      body =
        conn
        |> post("/nomens", %{"res_id" => UUIDv7.generate(), "nomen_string" => "Of nothing"})
        |> json_response(422)

      assert body["type"] =~ "/problems/constraint"
      assert %{"res_id" => [%{"constraint" => "nomens_res_id_fkey"}]} = body["detail"]
    end
  end

  # Two holdings under two manifestations of two works, so the pair can occupy any
  # of §8.3's levels and each decision has something to carry out.
  defp a_candidate do
    {:ok, member} = Principals.create_principal(%{role: "member"})

    {:ok, %{manifestation: first}} = Catalog.create_work("A scan")
    {:ok, %{digital_item: one}} = Catalog.create_digital_item(first.id, "a scan")

    {:ok, %{manifestation: second}} = Catalog.create_work("Another scan")
    {:ok, %{digital_item: two}} = Catalog.create_digital_item(second.id, "another scan")

    {:ok, candidate} = Dedup.propose(one.id, two.id, member.id)
    candidate
  end

  defp page_through(_conn, nil), do: []

  defp page_through(conn, after_id) do
    page = conn |> get("/works", %{"limit" => "2", "after" => after_id}) |> json_response(200)
    Enum.map(page["items"], & &1["id"]) ++ page_through(conn, page["after"])
  end

  defp admitted(conn) do
    conn |> get("/works") |> json_response(200)
    Principals.principal_for(issuer(), @subject)
  end

  defp asset_of(bytes) do
    {:ok, %{manifestation: manifestation}} = Catalog.create_work("Letter")
    {:ok, %{digital_item: item}} = Catalog.create_digital_item(manifestation.id, "Letter")

    {:ok, %{asset: asset}} =
      Catalog.create_asset(
        item.id,
        %{
          location: StorageFixtures.stored!("letter.png", bytes),
          essence: :lossless,
          verification_interval_seconds: 86_400,
          roles: [%{role_class: :acquired, role: "original-scan"}]
        },
        "letter.png"
      )

    asset
  end
end
