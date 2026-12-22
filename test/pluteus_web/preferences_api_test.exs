defmodule PluteusWeb.PreferencesApiTest do
  @moduledoc "The principal's preferences resource."

  use PluteusWeb.ConnCase, async: true

  alias Pluteus.Preferences.Registry

  @ada "ada@example.test"
  @grace "grace@example.test"

  describe "spec-07 §4.1. The principal's own preferences" do
    test "every key is answered, defaulted where nothing is set", %{conn: conn} do
      body = conn |> through_proxy(@ada) |> get("/preferences") |> json_response(200)

      assert body["preferences"] == Registry.defaults()

      for key <- Registry.keys() do
        assert Map.has_key?(body["preferences"], key),
               "#{key} is settable and is not answered, so a client cannot show it"
      end
    end

    test "a set is written and answered back whole", %{conn: conn} do
      body =
        conn
        |> through_proxy(@ada)
        |> put("/preferences", %{"preferences" => %{"motion" => "reduced", "theme" => "light"}})
        |> json_response(200)

      assert body["preferences"]["motion"] == "reduced"
      assert body["preferences"]["theme"] == "light"
      assert body["preferences"]["density"] == Registry.default("density")
    end

    test "§17.4 and §9.2 a caption property and a browse mode are settable over the wire", %{
      conn: conn
    } do
      body =
        conn
        |> through_proxy(@ada)
        |> put("/preferences", %{
          "preferences" => %{"caption_ground" => "none", "browse_people" => "hidden"}
        })
        |> json_response(200)

      assert body["preferences"]["caption_ground"] == "none"
      assert body["preferences"]["browse_people"] == "hidden"
    end

    test "A.3.6's reading properties are settable over the wire", %{conn: conn} do
      body =
        conn
        |> through_proxy(@ada)
        |> put("/preferences", %{
          "preferences" => %{
            "reading_face" => "sans",
            "reading_measure" => "52",
            "reading_alignment" => "justify",
            "reading_hyphenation" => "on"
          }
        })
        |> json_response(200)

      assert body["preferences"]["reading_face"] == "sans"
      assert body["preferences"]["reading_measure"] == "52"
      assert body["preferences"]["reading_alignment"] == "justify"
      assert body["preferences"]["reading_hyphenation"] == "on"
    end

    test "a reading measure outside its range is refused and names the range", %{conn: conn} do
      body =
        conn
        |> through_proxy(@ada)
        |> put("/preferences", %{"preferences" => %{"reading_measure" => "300"}})
        |> json_response(422)

      assert body["preference"] == "reading_measure"
      assert body["admits"]["unit"] == "ch"
      assert body["admits"]["maximum"] == 90
    end
  end

  describe "spec-10 §14.5. Not visible to another" do
    test "spec-10 §21 one principal's preferences do not appear in another's answer", %{
      conn: conn
    } do
      conn
      |> through_proxy(@ada)
      |> put("/preferences", %{"preferences" => %{"motion" => "reduced"}})
      |> json_response(200)

      body = build_conn() |> through_proxy(@grace) |> get("/preferences") |> json_response(200)

      assert body["preferences"]["motion"] == Registry.default("motion")
    end

    test "spec-07 §4.5 no route names a principal, so no request asks for another's" do
      preference_routes =
        PluteusWeb.Router.__routes__()
        |> Enum.filter(&String.starts_with?(&1.path, "/preferences"))

      assert preference_routes != []

      for route <- preference_routes do
        assert route.path == "/preferences"
        refute route.path =~ ":"
      end
    end
  end

  describe "spec-07 §4.5. Refusals" do
    test "an unknown key is 400 and names itself", %{conn: conn} do
      body =
        conn
        |> through_proxy(@ada)
        |> put("/preferences", %{"preferences" => %{"favourite_colour" => "blue"}})
        |> json_response(400)

      assert body["title"] == "invalid-request"
      assert body["detail"] =~ "favourite_colour"
    end

    test "a value outside its domain is 422 and names the domain", %{conn: conn} do
      body =
        conn
        |> through_proxy(@ada)
        |> put("/preferences", %{"preferences" => %{"motion" => "sideways"}})
        |> json_response(422)

      assert body["title"] == "constraint"
      assert body["preference"] == "motion"
      assert body["admits"]["values"] == ["system", "full", "reduced"]
    end

    test "one bad value leaves the rest of the set unwritten", %{conn: conn} do
      conn
      |> through_proxy(@ada)
      |> put("/preferences", %{"preferences" => %{"theme" => "light", "motion" => "sideways"}})
      |> json_response(422)

      body = build_conn() |> through_proxy(@ada) |> get("/preferences") |> json_response(200)

      assert body["preferences"]["theme"] == Registry.default("theme")
    end

    test "a body naming nothing to set is 400", %{conn: conn} do
      body =
        conn
        |> through_proxy(@ada)
        |> put("/preferences", %{"preferences" => %{}})
        |> json_response(400)

      assert body["title"] == "invalid-request"
    end
  end

  describe "spec-07 §3.4. Not reachable by an app password" do
    test "the resource is behind forward authentication", %{conn: conn} do
      assert conn |> get("/preferences") |> json_response(401)
    end
  end
end
