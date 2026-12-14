defmodule PluteusWeb.AppPasswordsTest do
  @moduledoc """
  App passwords and the OpenSubsonic envelope: spec-07 §3, §6.1, §6.2 and
  criteria 1 to 5 and 14 to 16.
  """

  use PluteusWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Administration
  alias Pluteus.Authorization
  alias Pluteus.PrincipalFixtures
  alias Pluteus.Principals
  alias Pluteus.Principals.AppPassword
  alias Pluteus.Principals.Device
  alias Pluteus.Principals.DeviceCredential
  alias Pluteus.Repo
  alias PluteusWeb.SubsonicController

  setup %{conn: conn} do
    subject = a_subject()

    created =
      conn
      |> through_proxy(subject)
      |> post("/devices", %{"label" => "Symfonium on phone"})
      |> json_response(201)

    %{
      subject: subject,
      ada: Principals.principal_for(issuer(), subject),
      password: created["app_password"],
      device_id: created["device"]["id"]
    }
  end

  describe "2. An app password is shown once, and stored encrypted and as a digest" do
    test "it is returned when it is created and never listed", context do
      %{conn: conn, password: password, device_id: id} = context

      assert password =~ ~r/^([0-9a-hjkmnp-tv-z]{4}-){4}[0-9a-hjkmnp-tv-z]{4}$/

      listed = conn |> through_proxy(context.subject) |> get("/devices") |> json_response(200)
      assert [%{"id" => ^id, "holds_app_password" => true} = entry] = listed["devices"]
      refute Map.has_key?(entry, "app_password")
      refute Jason.encode!(listed) =~ password
    end

    test "neither stored form is the password, and the sealed one opens to it", context do
      credential = Principals.credential_on(context.ada.id, context.device_id)

      assert credential.password_digest ==
               :sha256 |> :crypto.hash(context.password) |> Base.encode16(case: :lower)

      refute String.contains?(credential.password_sealed, context.password)
      assert AppPassword.open!(credential) == context.password
      refute inspect(credential) =~ inspect(credential.password_sealed)
    end

    test "one sealed password moved onto another credential does not open", context do
      mine = Principals.credential_on(context.ada.id, context.device_id)
      other = PrincipalFixtures.an_app_password(context.ada.id, "a laptop").credential

      assert_raise RuntimeError, ~r/does not open/, fn ->
        AppPassword.open!(%{other | password_sealed: mine.password_sealed})
      end
    end

    test "the store refuses a digest without the encrypted password", context do
      assert_raise Postgrex.Error, ~r/app_password_is_whole/, fn ->
        Repo.query!(
          "UPDATE device_credentials SET password_sealed = NULL WHERE device_id = $1",
          [Ecto.UUID.dump!(context.device_id)]
        )
      end
    end

    test "revoking forgets it, and it signs in no way at all", context do
      %{conn: conn, password: password, device_id: id, ada: ada} = context

      conn |> through_proxy(context.subject) |> delete("/devices/#{id}") |> json_response(200)

      assert %DeviceCredential{password_digest: nil, password_sealed: nil} =
               Principals.credential_on(ada.id, id)

      assert error_code(conn, %{"apiKey" => password}) == 44
      assert error_code(conn, %{"u" => ada.username, "p" => password}) == 40
      assert error_code(conn, Map.put(token(password), "u", ada.username)) == 40
    end

    test "a retired principal's signs in no way at all", context do
      %{conn: conn, password: password, ada: ada} = context
      {:ok, admin} = Principals.create_principal(%{role: "administrator"})
      {:ok, _} = Administration.retire_principal(admin, ada.id)

      assert error_code(conn, %{"apiKey" => password}) == 44
      assert error_code(conn, %{"u" => ada.username, "p" => password}) == 40
      assert error_code(conn, Map.put(token(password), "u", ada.username)) == 40
    end

    test "another principal cannot revoke the credential", context do
      assert context.conn
             |> through_proxy(a_subject("grace"))
             |> delete("/devices/#{context.device_id}")
             |> json_response(404)

      assert Principals.credential_on(context.ada.id, context.device_id).revoked_at == nil
    end
  end

  describe "1. The native API refuses an app password" do
    test "one with no forward-authenticated identity reaches nothing", context do
      %{conn: conn, password: password} = context

      assert conn |> via_proxy() |> get("/devices", %{"apiKey" => password}) |> response(401)

      assert conn
             |> via_proxy()
             |> get("/devices", %{"u" => context.ada.username, "p" => password})
             |> response(401)
    end

    test "in a header or not", %{conn: conn, password: password} do
      assert conn
             |> via_proxy()
             |> put_req_header("x-api-key", password)
             |> get("/works")
             |> response(401)
    end
  end

  describe "3. The surface refuses a request that did not come through the proxy" do
    test "an app password without the proxy's assertion is not read", context do
      response =
        context.conn |> get("/rest/ping", %{"apiKey" => context.password}) |> response(401)

      assert response =~ "did not come through the authenticating proxy"
    end
  end

  describe "4. An app password signs in wherever the protocol has a place for one" do
    test "as an API key", %{conn: conn, password: password, ada: ada} do
      assert named(conn, %{"apiKey" => password}) == ada.username
    end

    test "as a password, written out or in hexadecimal", context do
      %{conn: conn, password: password, ada: ada} = context

      assert named(conn, %{"u" => ada.username, "p" => password}) == ada.username

      for case <- [:lower, :upper] do
        encoded = "enc:" <> Base.encode16(password, case: case)
        assert named(conn, %{"u" => ada.username, "p" => encoded}) == ada.username
      end
    end

    test "as a salted token, whose digits may be in either case", context do
      %{conn: conn, password: password, ada: ada} = context
      token = token(password)

      assert named(conn, Map.put(token, "u", ada.username)) == ada.username

      assert named(
               conn,
               %{token | "t" => String.upcase(token["t"])} |> Map.put("u", ada.username)
             ) ==
               ada.username
    end

    test "with the username in any case", %{conn: conn, password: password, ada: ada} do
      assert named(conn, %{"u" => String.upcase(ada.username), "p" => password}) == ada.username
    end

    test "each of several a principal holds, by token, names its own device", context do
      %{conn: conn, ada: ada} = context
      laptop = PrincipalFixtures.a_narrowed_credential(ada.id, "a laptop", [:read_catalog])

      assert subsonic(conn, "getUser", %{"username" => ada.username}, token_for(context))["user"][
               "streamRole"
             ]

      refute subsonic(
               conn,
               "getUser",
               %{"username" => ada.username},
               Map.put(token(laptop.password), "u", ada.username)
             )["user"]["streamRole"]
    end

    test "a username and an app password that do not belong together are error 40", context do
      %{conn: conn, password: password, ada: ada} = context
      grace = a_principal("grace")

      for credential <- [
            %{"u" => ada.username, "p" => "not the app password"},
            %{"u" => "nobody", "p" => password},
            %{"u" => grace.username, "p" => password},
            Map.put(token("not the app password"), "u", ada.username),
            Map.put(token(password), "u", grace.username),
            %{token(password) | "s" => "another salt"} |> Map.put("u", ada.username)
          ] do
        assert error_code(conn, credential) == 40, inspect(credential)
      end
    end

    test "an API key that is no app password is error 44", %{conn: conn} do
      assert error_code(conn, %{"apiKey" => "not-an-app-password"}) == 44
    end

    test "both refusals say where an app password is made", %{conn: conn} do
      for credential <- [%{"u" => "nobody", "p" => "nothing"}, %{"apiKey" => "nothing"}] do
        assert failure(conn, credential)["helpUrl"] == PluteusWeb.Endpoint.url() <> "/account"
      end
    end

    test "two of them at once are error 43", context do
      %{conn: conn, password: password, ada: ada} = context

      for credential <- [
            %{"u" => ada.username, "apiKey" => password},
            %{"p" => password, "apiKey" => password},
            Map.put(token(password), "apiKey", password),
            token(password) |> Map.put("u", ada.username) |> Map.put("p", password)
          ] do
        assert error_code(conn, credential) == 43, inspect(credential)
      end
    end

    test "none, or a part of one, is error 10 naming what is missing", context do
      %{conn: conn, password: password, ada: ada} = context

      for {credential, missing} <- [
            {%{}, "u"},
            {%{"p" => password}, "u"},
            {token(password), "u"},
            {%{"u" => ada.username}, "p"},
            {%{"u" => ada.username, "t" => token(password)["t"]}, "s"}
          ] do
        assert %{"code" => 10, "message" => message} = failure(conn, credential)
        assert message == "Required parameter is missing: #{missing}"
      end
    end
  end

  describe "an app password may arrive in a header" do
    test "which signs in, and a password beside it is ignored", context do
      body =
        context.conn
        |> via_proxy()
        |> put_req_header("x-api-key", context.password)
        |> get("/rest/tokenInfo", %{"u" => "ada", "p" => "whatever", "f" => "json"})
        |> json_response(200)

      assert body["subsonic-response"]["status"] == "ok"
      assert body["subsonic-response"]["tokenInfo"]["username"] == context.ada.username
    end

    test "one that is none is error 44", %{conn: conn} do
      assert conn
             |> via_proxy()
             |> put_req_header("x-api-key", "not-an-app-password")
             |> get("/rest/ping", %{"f" => "json"})
             |> json_response(200)
             |> get_in(["subsonic-response", "error", "code"]) == 44
    end

    test "two in the header are conflicting mechanisms", %{conn: conn, password: password} do
      assert conn
             |> via_proxy()
             |> put_req_header("x-api-key", password)
             |> Plug.Conn.prepend_req_headers([{"x-api-key", password}])
             |> get("/rest/ping", %{"f" => "json"})
             |> json_response(200)
             |> get_in(["subsonic-response", "error", "code"]) == 43
    end
  end

  describe "an app that is a page at another address may read the answers" do
    test "whether the request succeeds or is refused", %{conn: conn, password: password} do
      for credential <- [%{"apiKey" => password}, %{"apiKey" => "nothing"}] do
        answered = conn |> via_proxy() |> get("/rest/ping", credential)

        assert get_resp_header(answered, "access-control-allow-origin") == ["*"]
        assert get_resp_header(answered, "access-control-allow-credentials") == []
      end
    end

    test "and its browser's question beforehand needs no app password", %{conn: conn} do
      answered =
        conn
        |> put_req_header("origin", "https://feishin.test")
        |> put_req_header("access-control-request-method", "POST")
        |> put_req_header("access-control-request-headers", "content-type,x-api-key")
        |> options("/rest/getTranscodeDecision")

      assert response(answered, 204) == ""
      assert get_resp_header(answered, "access-control-allow-origin") == ["*"]
      assert get_resp_header(answered, "access-control-allow-methods") == ["GET, POST"]
      assert get_resp_header(answered, "access-control-allow-headers") == ["*"]
    end

    test "and nothing beyond that surface allows it", %{conn: conn, subject: subject} do
      answered = conn |> through_proxy(subject) |> get("/devices")

      assert response(answered, 200)
      assert get_resp_header(answered, "access-control-allow-origin") == []
    end
  end

  describe "14. Every response carries the OpenSubsonic fields, in XML or JSON" do
    test "XML by default", %{conn: conn, password: password} do
      body = conn |> via_proxy() |> get("/rest/ping", %{"apiKey" => password}) |> response(200)

      assert body =~ ~s(<?xml version="1.0" encoding="UTF-8"?>)
      assert body =~ ~s(<subsonic-response openSubsonic="true" serverVersion=)

      assert body =~
               ~s(status="ok" type="pluteus" version="1.16.1" xmlns="http://subsonic.org/restapi"/>)
    end

    test "JSON on f=json, and the .view suffix and form POST both reach the endpoint",
         %{conn: conn, password: password} do
      for request <- [
            fn c -> get(c, "/rest/ping.view", %{"apiKey" => password, "f" => "json"}) end,
            fn c -> post(c, "/rest/ping", %{"apiKey" => password, "f" => "json"}) end
          ] do
        body = conn |> via_proxy() |> request.() |> json_response(200)

        assert %{
                 "status" => "ok",
                 "version" => "1.16.1",
                 "type" => "pluteus",
                 "openSubsonic" => true,
                 "serverVersion" => _
               } = body["subsonic-response"]
      end
    end
  end

  describe "15. The extensions advertised are those this deployment implements" do
    @tag :criterion_15_awaits_spec_08
    test "each at version 1", %{conn: conn, password: password} do
      # spec-07 §6.2 names `transcoding` and `transcodeOffset` too. They describe
      # `getTranscodeDecision` and `getTranscodeStream`, which are not provided, and
      # §6.2 forbids advertising an extension that is not there.
      advertised =
        subsonic(conn, "getOpenSubsonicExtensions", %{}, %{"apiKey" => password})

      assert Enum.sort_by(advertised["openSubsonicExtensions"], & &1["name"]) == [
               %{"name" => "apiKeyAuthentication", "versions" => [1]},
               %{"name" => "formPost", "versions" => [1]},
               %{"name" => "indexBasedQueue", "versions" => [1]},
               %{"name" => "playbackReport", "versions" => [1]},
               %{"name" => "songLyrics", "versions" => [1]},
               %{"name" => "sonicSimilarity", "versions" => [1]},
               %{"name" => "topSongsByArtistId", "versions" => [1]}
             ]
    end

    test "to a client that has not signed in, or has sent a wrong password", context do
      %{conn: conn, password: password, ada: ada} = context

      signed_in = subsonic(conn, "getOpenSubsonicExtensions", %{}, %{"apiKey" => password})
      assert signed_in["status"] == "ok"

      for sent <- [%{}, %{"u" => ada.username}, %{"u" => ada.username, "p" => "wrong"}],
          endpoint <- ~w(getOpenSubsonicExtensions getOpenSubsonicExtensions.view) do
        assert subsonic(conn, endpoint, %{}, sent) == signed_in
      end
    end

    test "only through the proxy, and no other endpoint without signing in", %{conn: conn} do
      assert conn |> get("/rest/getOpenSubsonicExtensions") |> response(401)

      surfaces = Enum.flat_map(SubsonicController.surfaces(), & &1.endpoints())

      for endpoint <-
            surfaces ++ (SubsonicController.ungranted() -- ~w(getOpenSubsonicExtensions)) do
        assert %{"error" => %{"code" => 10}} = subsonic(conn, endpoint, %{}, %{})
      end
    end
  end

  describe "spec-06 17. An app password identifies its principal only on the exempt surface, only through the proxy, and not once its device is revoked" do
    test "all three conditions together, so no one of them carries the rule alone", context do
      %{conn: conn, password: password, device_id: id, ada: ada} = context

      # On the exempt surface, through the proxy: it names its principal.
      assert named(conn, %{"apiKey" => password}) == ada.username

      # Off the exempt surface it reaches nothing, whatever it names.
      assert get(conn, "/works", %{"apiKey" => password}).status == 401

      # And on the exempt surface without the proxy's assertion it is not read, so it
      # is never the whole of a request's authentication.
      assert conn |> get("/rest/ping", %{"apiKey" => password}) |> Map.fetch!(:status) == 401

      # Revoking the device ends it, without touching the principal.
      conn |> through_proxy(context.subject) |> delete("/devices/#{id}") |> json_response(200)

      assert error_code(conn, %{"apiKey" => password}) == 44
      assert Principals.principal_for(issuer(), context.subject).id == ada.id
    end
  end

  describe "spec-06 18 and [spec-10] 55. A device holds a credential per principal" do
    setup %{device_id: device_id} do
      grace = a_principal("grace")

      %{password: password} =
        PrincipalFixtures.another_credential(grace.id, Repo.get!(Device, device_id))

      %{grace: grace, grace_password: password}
    end

    test "two principals enrol on one device, and each app password names its own", context do
      %{conn: conn, device_id: device_id, ada: ada, grace: grace} = context

      # One device, two credentials on it.
      assert Repo.aggregate(from(d in Device, where: d.id == ^device_id), :count) == 1

      assert Repo.all(
               from c in DeviceCredential,
                 where: c.device_id == ^device_id,
                 select: c.principal_id,
                 order_by: c.bound_at
             ) == [ada.id, grace.id]

      assert named(conn, %{"apiKey" => context.password}) == ada.username
      assert named(conn, %{"apiKey" => context.grace_password}) == grace.username
    end

    test "revoking one leaves the others usable", context do
      %{conn: conn, device_id: device_id, grace: grace} = context

      conn
      |> through_proxy(context.subject)
      |> delete("/devices/#{device_id}")
      |> response(200)

      assert error_code(conn, %{"apiKey" => context.password}) == 44
      assert named(conn, %{"apiKey" => context.grace_password}) == grace.username
    end

    test "each principal's listing shows its own credential on the device", context do
      %{conn: conn, device_id: device_id} = context

      for subject <- [context.subject, hd(Principals.identities_of(context.grace.id)).subject] do
        listed = conn |> through_proxy(subject) |> get("/devices") |> json_response(200)

        assert [%{"id" => ^device_id, "holds_app_password" => true}] = listed["devices"]
      end
    end
  end

  describe "spec-06 19. A narrowed credential is refused outside its grant, and does not widen" do
    setup %{ada: ada} do
      %{
        narrowed:
          PrincipalFixtures.a_narrowed_credential(ada.id, "a television", [:read_catalog]),
        full: PrincipalFixtures.an_app_password(ada.id, "a laptop")
      }
    end

    test "every operation outside the grant is refused, and the grant is why",
         %{conn: conn, narrowed: narrowed, full: full} do
      # Read the catalog it may, so the refusals below are not a broken surface.
      assert subsonic(conn, "getArtists", %{}, %{"apiKey" => narrowed.password})["status"] == "ok"

      for endpoint <- ~w(stream download scrobble star getNowPlaying getBookmarks getPlayQueue) do
        assert refusal(conn, endpoint, narrowed.password) == 50

        # The same request under a full credential is refused for some other reason
        # or not at all, never for the grant. That is what makes the 50 the grant's.
        refute refusal(conn, endpoint, full.password) == 50
      end
    end

    test "no grant names an administrative operation or identity mapping",
         %{narrowed: narrowed, full: full} do
      for credential <- [narrowed.credential, full.credential],
          power <- Authorization.administration() ++ [:add_identity_to_self, :write_catalog] do
        refute Authorization.granted?(credential, power)
      end
    end

    test "the store refuses to record one", %{ada: ada} do
      device = PrincipalFixtures.a_device(ada.id, "another screen")

      assert_raise Postgrex.Error, ~r/grant_is_grantable/, fn ->
        Repo.query!(
          """
          UPDATE device_credentials SET granted = ARRAY['set_role']
          WHERE device_id = $1 AND principal_id = $2
          """,
          [Ecto.UUID.dump!(device.id), Ecto.UUID.dump!(ada.id)]
        )
      end
    end

    test "it does not widen when its principal's role changes",
         %{conn: conn, ada: ada, narrowed: narrowed} do
      {:ok, admin} = Principals.create_principal(%{role: "administrator"})
      {:ok, _} = Administration.set_role(admin, ada.id, "administrator")

      assert Principals.credential_on(ada.id, narrowed.device.id).granted == [:read_catalog]
      assert refusal(conn, "scrobble", narrowed.password) == 50

      # And the surface reports the grant rather than the new role.
      user =
        subsonic(conn, "getUser", %{"username" => ada.username}, %{
          "apiKey" => narrowed.password
        })["user"]

      assert user["adminRole"] == false
      assert user["streamRole"] == false
      assert user["playlistRole"] == false
    end

    test "the store refuses to change a grant at all", %{ada: ada, narrowed: narrowed} do
      assert_raise Postgrex.Error, ~r/credential_grant_is_immutable/, fn ->
        Repo.query!(
          """
          UPDATE device_credentials SET granted = ARRAY['read_catalog','stream']
          WHERE device_id = $1 AND principal_id = $2
          """,
          [Ecto.UUID.dump!(narrowed.device.id), Ecto.UUID.dump!(ada.id)]
        )
      end
    end

    test "every endpoint is classified, and only four are answerable with nothing granted" do
      for surface <- SubsonicController.surfaces(), endpoint <- surface.endpoints() do
        assert is_list(surface.operations(endpoint)),
               "#{endpoint} has no classification"
      end

      ungranted =
        for surface <- SubsonicController.surfaces(),
            endpoint <- surface.endpoints(),
            surface.operations(endpoint) == [],
            do: endpoint

      assert ungranted == ["getUser"]

      assert SubsonicController.ungranted() ==
               ~w(ping getLicense getOpenSubsonicExtensions tokenInfo)
    end
  end

  describe "16. An endpoint not provided answers error 0 naming it" do
    test "podcasts are not provided, and say so", %{conn: conn, password: password} do
      assert %{"status" => "failed", "error" => %{"code" => 0, "message" => message}} =
               subsonic(conn, "getPodcasts", %{}, %{"apiKey" => password})

      assert message =~ "getPodcasts"
    end
  end

  # What a client sends for an app password it does not want to put in a request.
  defp token(password) do
    salt = "c19b2d"

    %{
      "t" => :md5 |> :crypto.hash(password <> salt) |> Base.encode16(case: :lower),
      "s" => salt
    }
  end

  defp token_for(%{password: password, ada: ada}),
    do: Map.put(token(password), "u", ada.username)

  defp a_principal(name), do: Principals.admit(issuer(), a_subject(name))

  defp named(conn, credential),
    do: subsonic(conn, "tokenInfo", %{}, credential)["tokenInfo"]["username"]

  defp error_code(conn, credential), do: failure(conn, credential)["code"]

  defp failure(conn, credential) do
    %{"status" => "failed", "error" => error} = subsonic(conn, "ping", %{}, credential)
    error
  end

  defp subsonic(conn, endpoint, params, credential) do
    conn
    |> via_proxy()
    |> get("/rest/#{endpoint}", params |> Map.merge(credential) |> Map.put("f", "json"))
    |> json_response(200)
    |> Map.fetch!("subsonic-response")
  end

  # The error code, or nil where the request did not fail. `stream` answers bytes
  # when it gets that far, so a success is not JSON at all.
  defp refusal(conn, endpoint, password) do
    response =
      conn
      |> via_proxy()
      |> get("/rest/#{endpoint}", %{"apiKey" => password, "f" => "json"})

    case get_resp_header(response, "content-type") do
      ["application/json" <> _rest] ->
        response |> json_response(200) |> get_in(["subsonic-response", "error", "code"])

      _other ->
        nil
    end
  end
end
