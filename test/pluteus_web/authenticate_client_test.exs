defmodule PluteusWeb.AuthenticateClientTest do
  @moduledoc "Which native API requests an app password opens, over every route there is."

  use PluteusWeb.ConnCase, async: false

  alias Pluteus.Administration
  alias Pluteus.Catalog
  alias Pluteus.Changes
  alias Pluteus.Changes.Release
  alias Pluteus.Consumption
  alias Pluteus.Preferences
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias PluteusWeb.Native

  @content "/assets/:id/content"
  @every_write 9_223_372_036_854_775_807

  setup do
    start_supervised!({Release, interval: 20})
    subject = a_subject()
    ada = Principals.admit(issuer(), subject)

    %{subject: subject, ada: ada, full: PrincipalFixtures.an_app_password(ada.id, "a laptop")}
  end

  describe "spec-07 §3.5 31. An app password is presented in a header" do
    test "either one signs its principal in", %{conn: conn, ada: ada, full: full} do
      for presented <- [bearer(conn, full.password), api_key(conn, full.password)] do
        answered = get(presented, "/works")

        assert json_response(answered, 200)
        assert answered.assigns.principal.id == ada.id
      end
    end

    test "the scheme's name is read in any case", %{conn: conn, full: full} do
      assert conn
             |> put_req_header("authorization", "bearer #{full.password}")
             |> get("/works")
             |> json_response(200)
    end

    test "in a query string it signs nobody in", %{conn: conn, full: full} do
      for query <- [%{"apiKey" => full.password}, %{"access_token" => full.password}] do
        assert conn |> get("/works", query) |> json_response(401)
      end
    end

    test "two of them are refused as malformed", %{conn: conn, full: full} do
      assert %{"title" => "invalid-request"} =
               conn
               |> bearer(full.password)
               |> api_key(full.password)
               |> get("/works")
               |> json_response(400)
    end

    test "another scheme presents none, and the session is read", context do
      conn = put_req_header(context.conn, "authorization", "Basic YWRhOmFkYQ==")

      assert conn |> get("/works") |> json_response(401)
      assert conn |> signed_in_as(context.subject) |> get("/works") |> json_response(200)
    end

    test "a session beside one is not read", %{conn: conn, subject: subject} do
      grace = Principals.admit(issuer(), a_subject("grace"))
      hers = PrincipalFixtures.a_narrowed_credential(grace.id, "a hub", [:read_catalog])
      conn = signed_in_as(conn, subject)

      answered = conn |> bearer(hers.password) |> get("/works")
      assert answered.assigns.principal.id == grace.id

      assert conn |> bearer(hers.password) |> get("/devices") |> json_response(403)
      assert conn |> bearer("no such password") |> get("/works") |> json_response(401)
    end
  end

  describe "spec-07 §3.5 An app password that signs nobody in is answered 401" do
    test "unknown, revoked and retired alike, naming the scheme", %{conn: conn} = context do
      revoked = PrincipalFixtures.an_app_password(context.ada.id, "a lost phone")
      {:ok, _} = Administration.revoke_credential(context.ada, revoked.device.id, context.ada.id)

      grace = Principals.admit(issuer(), a_subject("grace"))
      retired = PrincipalFixtures.an_app_password(grace.id, "a hub")
      {:ok, admin} = Principals.create_principal(%{role: "administrator"})
      {:ok, _} = Administration.retire_principal(admin, grace.id)

      answers =
        for password <- ["no such password", revoked.password, retired.password] do
          answered = conn |> bearer(password) |> get("/works")

          assert get_resp_header(answered, "www-authenticate") == ["Bearer"]
          json_response(answered, 401)
        end

      assert [%{"title" => "unauthenticated"}] = Enum.uniq(answers)
    end

    test "a request presenting nothing is told the scheme too", %{conn: conn} do
      assert conn |> get("/works") |> get_resp_header("www-authenticate") == ["Bearer"]
    end
  end

  describe "spec-07 §3.5 32. Every native API route is classified" do
    test "one granted everything opens every read but devices and preferences",
         %{conn: conn, full: full} do
      {opened, refused} = divided(conn, full.password)

      assert Enum.all?(opened, fn {verb, _path} -> verb == :get end)
      assert {:get, "/works/:id"} in opened
      assert {:get, "/works"} in opened
      assert {:get, "/findings"} in opened
      assert {:get, "/changes"} in opened
      assert {:get, "/platform-events"} in opened
      assert {:get, @content} in opened

      assert for({:get, path} <- refused, do: path) |> Enum.sort() == ["/devices", "/preferences"]
    end

    test "one granted reading the catalog opens no bytes", %{conn: conn, ada: ada} do
      %{password: password} =
        PrincipalFixtures.a_narrowed_credential(ada.id, "a hub", [:read_catalog])

      {_opened, refused} = divided(conn, password)

      assert for({:get, path} <- refused, do: path) |> Enum.sort() ==
               [@content, "/devices", "/preferences"]
    end

    test "one granted streaming opens bytes alone", %{conn: conn, ada: ada} do
      %{password: password} =
        PrincipalFixtures.a_narrowed_credential(ada.id, "a speaker", [:stream])

      assert {[{:get, @content}], _refused} = divided(conn, password)
    end

    test "one granted its own consumption opens nothing", %{conn: conn, ada: ada} do
      %{password: password} =
        PrincipalFixtures.a_narrowed_credential(ada.id, "a scrobbler", [:own_consumption])

      assert {[], _refused} = divided(conn, password)
    end

    test "a path of no route is opened by none" do
      assert Native.opened_by("GET", ["works", "id", "anything-else"]) == nil
      assert Native.opened_by("GET", ["anything-else"]) == nil
      assert Native.opened_by("POST", ["works"]) == nil
    end
  end

  describe "spec-07 §3.5 33. An app password reaches only what is its principal's or the household's" do
    setup %{ada: ada} do
      grace = Principals.admit(issuer(), a_subject("grace"))
      {:ok, catalogued} = Catalog.create_work("Kind of Blue")

      %{
        grace: grace,
        hers: PrincipalFixtures.an_app_password(grace.id, "a hub"),
        held: %{
          "works" => catalogued.work.id,
          "expressions" => catalogued.expression.id,
          "manifestations" => catalogued.manifestation.id,
          "devices" => PrincipalFixtures.a_device(ada.id, "a phone").id
        }
      }
    end

    test "what a person consumes changes no answer, to them or to anyone else", context do
      %{conn: conn, ada: ada, full: full, hers: hers, held: held} = context

      to_ada = answers(conn, full.password, held)
      to_grace = answers(conn, hers.password, held)
      written = Changes.feed(0, 500, @every_write)
      assert written != []

      for path <- ["works", "expressions", "manifestations"] do
        assert {200, _body} = to_ada["/#{path}/:id"]
        consume_every_way(ada.id, full.device.id, held[path])
      end

      assert [_, _, _] = Consumption.starred(ada.id)
      assert [_, _, _] = Consumption.playlists(ada.id)
      assert [_, _, _] = Consumption.bookmarks(ada.id)
      assert Consumption.play_queue(ada.id)

      assert changed(to_ada, answers(conn, full.password, held)) == []
      assert changed(to_grace, answers(conn, hers.password, held)) == []
      assert Changes.feed(0, 500, @every_write) == written
    end

    test "no write made with one changes another person's devices or preferences", context do
      %{conn: conn, ada: ada, full: full, hers: hers, held: held} = context
      {:ok, _set} = Preferences.set(ada.id, "theme", "light")

      kept = fn -> {Principals.credentials_of(ada.id), Preferences.held_by(ada.id)} end
      before = kept.()

      for %{verb: verb, path: path} <- native_routes(), verb != :get do
        answered =
          conn
          |> bearer(hers.password)
          |> dispatch(PluteusWeb.Endpoint, verb, addressed(path, held), %{
            "principal_id" => ada.id,
            "preferences" => %{"theme" => "dark"}
          })

        assert {verb, path, answered.status} == {verb, path, 403}
      end

      assert kept.() == before
      assert conn |> bearer(full.password) |> get("/works") |> json_response(200)
    end

    test "each acts as its own principal, on a device they share too", context do
      %{conn: conn, ada: ada, grace: grace, full: full, held: held} = context
      shared = PrincipalFixtures.another_credential(grace.id, full.device)

      for {principal, language, name} <- [
            {ada, "de", "Eine Art von Blau"},
            {grace, "fr", "Une sorte de bleu"}
          ] do
        {:ok, _nomen} =
          Catalog.create_nomen(%{
            res_id: held["works"],
            nomen_string: name,
            language: language
          })

        {:ok, _set} = Preferences.set(principal.id, "language", language)
      end

      named = fn password ->
        answered = conn |> bearer(password) |> get("/works/#{held["works"]}")
        {answered.assigns.principal.id, json_response(answered, 200)["name"]["value"]}
      end

      assert named.(full.password) == {ada.id, "Eine Art von Blau"}
      assert named.(shared.password) == {grace.id, "Une sorte de bleu"}
    end
  end

  describe "spec-07 §3.5 A refusal says what would open the request" do
    test "the operation, where a grant would", %{conn: conn, ada: ada} do
      %{password: password} =
        PrincipalFixtures.a_narrowed_credential(ada.id, "a hub", [:read_catalog])

      assert %{"title" => "not-granted", "operation" => "stream"} =
               conn
               |> bearer(password)
               |> get("/assets/#{Ecto.UUID.generate()}/content")
               |> json_response(403)
    end

    test "and none where no grant would, leaving what was asked undone", context do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")
      conn = bearer(context.conn, context.full.password)

      refused = conn |> delete("/works/#{work.id}") |> json_response(403)

      assert refused["title"] == "not-granted"
      refute Map.has_key?(refused, "operation")
      assert conn |> get("/works/#{work.id}") |> json_response(200)
    end

    test "before a forgery check can answer for it", %{conn: conn, full: full} do
      assert conn
             |> put_private(:plug_skip_csrf_protection, false)
             |> bearer(full.password)
             |> post("/nomens", %{})
             |> json_response(403)
             |> Map.fetch!("title") == "not-granted"
    end
  end

  describe "spec-07 §3.1 1. A page is a session's" do
    test "an app password presented with a request for one is not read", context do
      conn =
        context.conn |> put_req_header("accept", "text/html") |> bearer(context.full.password)

      for path <- ["/everything", "/works", "/account", "/settings"] do
        assert conn |> get(path) |> redirected_to() =~ "/auth/sign-in"
      end
    end
  end

  describe "spec-07 §4.4 What is opened is served as a session is served it" do
    test "a representation is the same", %{conn: conn, subject: subject, full: full} do
      {:ok, %{work: work}} = Catalog.create_work("Kind of Blue")

      assert conn |> bearer(full.password) |> get("/works/#{work.id}") |> json_response(200) ==
               conn |> signed_in_as(subject) |> get("/works/#{work.id}") |> json_response(200)
    end
  end

  describe "spec-07 §4.3 POST /devices takes what to grant" do
    test "and records it", %{conn: conn, subject: subject} do
      created =
        conn
        |> signed_in_as(subject)
        |> post("/devices", %{"label" => "a hub", "granted" => ["read_catalog"]})
        |> json_response(201)

      assert created["device"]["granted"] == ["read_catalog"]
    end

    test "an operation named twice once", %{conn: conn, subject: subject} do
      created =
        conn
        |> signed_in_as(subject)
        |> post("/devices", %{"label" => "a speaker", "granted" => ["stream", "stream"]})
        |> json_response(201)

      assert created["device"]["granted"] == ["stream"]
    end

    test "on a device that exists too", %{conn: conn, full: full} do
      created =
        conn
        |> signed_in_as(a_subject("grace"))
        |> post("/devices", %{"device_id" => full.device.id, "granted" => ["stream"]})
        |> json_response(201)

      assert created["device"]["granted"] == ["stream"]
    end

    test "everything where it is not stated", %{conn: conn, subject: subject} do
      created =
        conn
        |> signed_in_as(subject)
        |> post("/devices", %{"label" => "a phone"})
        |> json_response(201)

      assert created["device"]["granted"] == ["read_catalog", "stream", "own_consumption"]
    end

    test "nothing, an unknown operation and what is no list are refused", context do
      conn = signed_in_as(context.conn, context.subject)

      for granted <- [[], ["write_catalog"], ["read_catalog", "set_role"], "read_catalog"] do
        assert conn
               |> put_req_header("content-type", "application/json")
               |> post("/devices", Jason.encode!(%{"label" => "a hub", "granted" => granted}))
               |> json_response(400)
      end

      assert [_only_the_laptop] = Principals.app_passwords_of(context.ada.id)
    end
  end

  defp answers(conn, password, held) do
    for %{verb: :get, path: path} <- native_routes(), into: %{} do
      answered = conn |> bearer(password) |> get(addressed(path, held))

      {path, {answered.status, answered.resp_body}}
    end
  end

  defp changed(before, now),
    do: for({path, answer} <- before, now[path] != answer, do: {path, answer, now[path]})

  defp consume_every_way(principal_id, device_id, res_id) do
    {:ok, _} = Consumption.star(principal_id, res_id)
    {:ok, _} = Consumption.rate(principal_id, res_id, 5)
    {:ok, _} = Consumption.dismiss(principal_id, res_id)
    {:ok, _} = Consumption.create_playlist(principal_id, "For the evening", [res_id])
    {:ok, _} = Consumption.bookmark(principal_id, res_id, device_id, 90_000, "the solo")
    {:ok, _} = Consumption.played(principal_id, device_id, res_id)
    :ok = Consumption.playing(principal_id, device_id, res_id)

    {:ok, _} =
      Consumption.save_play_queue(
        principal_id,
        [%{res_id: res_id, queued_from: nil}],
        0,
        1_000,
        device_id
      )
  end

  defp native_routes, do: Enum.filter(PluteusWeb.Router.__routes__(), &native?/1)

  defp divided(conn, password) do
    native_routes()
    |> Enum.map(fn %{verb: verb, path: path} ->
      answered =
        conn |> bearer(password) |> dispatch(PluteusWeb.Endpoint, verb, addressed(path), %{})

      assert answered.status != 401
      {{verb, path}, answered.status}
    end)
    |> Enum.split_with(fn {_route, status} -> status != 403 end)
    |> then(fn {opened, refused} ->
      {Enum.map(opened, &elem(&1, 0)), Enum.map(refused, &elem(&1, 0))}
    end)
  end

  defp native?(%{verb: verb, path: path}) do
    method = verb |> Atom.to_string() |> String.upcase()

    %{pipe_through: pipelines} =
      Phoenix.Router.route_info(PluteusWeb.Router, method, addressed(path), "localhost")

    Enum.any?(pipelines, &(&1 in [:api, :entity]))
  end

  defp addressed(path, held \\ %{}) do
    ["", collection | _within] = segments = String.split(path, "/")
    id = Map.get(held, collection, "00000000-0000-7000-8000-000000000000")

    Enum.map_join(segments, "/", fn
      ":" <> _name -> id
      segment -> segment
    end)
  end

  defp bearer(conn, password), do: put_req_header(conn, "authorization", "Bearer #{password}")

  defp api_key(conn, password), do: put_req_header(conn, "x-api-key", password)
end
