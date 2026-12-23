defmodule PluteusWeb.ErrorHTMLTest do
  use PluteusWeb.ConnCase, async: true

  import Phoenix.Template, only: [render_to_string: 4]

  test "renders 404.html" do
    html = render_to_string(PluteusWeb.ErrorHTML, "404", "html", [])

    assert html =~ ~r/<title>\s*Not found\s*<\/title>/
    assert html =~ ~r/<h1[^>]*>\s*Not found\s*<\/h1>/
  end

  test "renders 500.html" do
    html = render_to_string(PluteusWeb.ErrorHTML, "500", "html", [])

    assert html =~ ~r/<h1[^>]*>\s*Internal server error\s*<\/h1>/
  end

  describe "A missing entity is answered in the form the request asked for" do
    setup %{conn: conn} do
      %{
        conn: conn |> through_proxy(a_subject()) |> on_a_surface(),
        missing: [
          "/works/#{Ecto.UUID.generate()}",
          "/artists/#{Ecto.UUID.generate()}",
          "/works/not-a-uuid"
        ]
      }
    end

    test "a browser gets a page at 404 stating the state", %{conn: conn, missing: missing} do
      for path <- missing do
        answered = conn |> put_req_header("accept", "text/html") |> get(path)

        assert html_response(answered, 404) =~ ~r/<h1[^>]*>\s*Not found\s*<\/h1>/
        refute answered.resp_body =~ "not-found"
      end
    end

    test "_format=html gets the same page", %{conn: conn, missing: missing} do
      for path <- missing do
        assert conn |> get(path, %{"_format" => "html"}) |> html_response(404) =~ "Not found"
      end
    end

    test "a client gets problem details at 404", %{conn: conn, missing: missing} do
      for path <- missing do
        answered = conn |> put_req_header("accept", "application/json") |> get(path)

        assert answered.status == 404
        assert ["application/problem+json" <> _] = get_resp_header(answered, "content-type")

        assert %{"title" => "not-found", "status" => 404, "instance" => ^path} =
                 Jason.decode!(answered.resp_body)
      end
    end
  end
end
