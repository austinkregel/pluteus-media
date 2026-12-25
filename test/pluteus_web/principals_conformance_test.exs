defmodule PluteusWeb.PrincipalsConformanceTest do
  @moduledoc "Identity, admission and onboarding under a signed-in session."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Catalog
  alias Pluteus.Onboarding
  alias Pluteus.Principals

  @owner "owner@household.test"

  describe "spec-06 §7 criterion 3. sub alone is never accepted: it is paired with its issuer" do
    test "a principal mapped under another issuer is not the one served", %{conn: conn} do
      {:ok, elsewhere} = Principals.create_principal(%{role: "member"})
      viewer = a_subject()

      {:ok, _} = Principals.bind_identity(elsewhere.id, "https://elsewhere.test", viewer)

      {:ok, %{work: work}} = Catalog.create_work("The Dig")

      assert get(signed_in_as(conn, viewer), "/works/#{work.id}").status == 200

      served = Principals.principal_for(issuer(), viewer)
      refute served.id == elsewhere.id
    end
  end

  describe "spec-06 §7 criterion 9. Whoever the provider admits is served as a Member" do
    test "a cousin added to the household's team is let in without further admission", %{
      conn: conn
    } do
      {:ok, %{work: work}} = Catalog.create_work("The Dig")
      cousin = a_subject("cousin")

      assert get(signed_in_as(conn, cousin), "/works/#{work.id}").status == 200
      assert Principals.principal_for(issuer(), cousin).role == "member"
    end
  end

  describe "spec-06 §7 criterion 12. Onboarding needs evidence of host access and closes once an Administrator exists" do
    @describetag :no_actor

    test "the page asks for the console's secret", %{conn: conn} do
      page = conn |> signed_in_as(@owner) |> get("/onboarding") |> html_response(200)

      assert page =~ ~s(id="onboarding-form")
    end

    test "the console's secret makes the member who gives it the first Administrator", %{
      conn: conn
    } do
      member = Principals.admit(issuer(), @owner)
      {:ok, secret} = Onboarding.prepare()

      conn = conn |> signed_in_as(@owner) |> post("/onboarding", %{"secret" => secret})

      assert redirected_to(conn) == "/"
      assert Principals.principal_for(issuer(), @owner).id == member.id
      assert Principals.get_principal(member.id).role == "administrator"
    end

    test "any other secret is refused", %{conn: conn} do
      {:ok, _secret} = Onboarding.prepare()

      conn =
        conn
        |> signed_in_as(@owner)
        |> post("/onboarding", %{"secret" => "not the one on the console"})

      assert html_response(conn, 403) =~ "Wrong secret"
      refute Onboarding.onboarded?()
    end

    test "the secret without a session is refused", %{conn: conn} do
      {:ok, secret} = Onboarding.prepare()

      assert conn |> post("/onboarding", %{"secret" => secret}) |> response(401)
      refute Onboarding.onboarded?()
    end

    test "once an Administrator exists it is not there at all", %{conn: conn} do
      {:ok, secret} = Onboarding.prepare()
      {:ok, _} = Onboarding.claim(secret, {issuer(), @owner})

      conn = signed_in_as(conn, "someone@household.test")

      assert conn |> get("/onboarding") |> response(404)
      assert conn |> post("/onboarding", %{"secret" => secret}) |> response(404)
      assert Onboarding.prepare() == {:error, :already_onboarded}
    end
  end

  describe "spec-06 §7 criterion 13. The System principal cannot be signed in as" do
    @describetag :no_actor

    test "it exists before the first Administrator does, who leaves it as it was" do
      refute Onboarding.onboarded?()
      system = Principals.system!()

      {:ok, secret} = Onboarding.prepare()
      {:ok, administrator} = Onboarding.claim(secret, {issuer(), @owner})

      assert administrator.role == "administrator"
      assert Principals.system!() == system
    end

    test "no identity names it, so whoever claims to be it is someone else", %{conn: conn} do
      system = Principals.system!()

      assert Principals.identities_of(system.id) == []

      served = conn |> signed_in_as("system") |> get("/design")

      refute served.assigns.principal.id == system.id
      assert served.assigns.principal.role == "member"
    end
  end
end
