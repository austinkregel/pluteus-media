defmodule PluteusWeb.ConnCase do
  @moduledoc "Case template for tests that exercise the HTTP layer, on the SQL sandbox."

  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint PluteusWeb.Endpoint

      use PluteusWeb, :verified_routes

      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      import PluteusWeb.ConnCase
    end
  end

  setup tags do
    {:ok, [conn: Phoenix.ConnTest.build_conn()] ++ Pluteus.DataCase.setup_sandbox(tags)}
  end

  @doc "A request from a browser a subject has signed in on, admitted if it is new."
  def signed_in_as(conn, subject) do
    Pluteus.Principals.admit(issuer(), subject)

    Plug.Test.put_req_cookie(conn, PluteusWeb.Session.cookie(), session(subject))
  end

  @doc "A subject's session cookie, signed in at a time."
  def session(subject, at \\ System.os_time(:second)),
    do: PluteusWeb.Session.minted(arrival(subject), at)

  @doc "What the provider says of a subject that signed in."
  def arrival(subject),
    do: %{issuer: issuer(), subject: subject, email: subject, id_token: "id-token"}

  @doc "A request from a device that has declared its surface."
  def on_a_surface(conn, distance \\ "near") do
    Plug.Test.put_req_cookie(conn, PluteusWeb.Surface.cookie(), distance)
  end

  @doc "A connected mount whose socket carries this session."
  def on_a_socket_with(conn, session),
    do: Plug.Conn.put_private(conn, :live_view_connect_info, %{session: session})

  @doc "A name between FIRST STRONG ISOLATE and POP DIRECTIONAL ISOLATE."
  def isolated(name), do: <<0x2068::utf8>> <> name <> <<0x2069::utf8>>

  @doc "The configured provider's issuer."
  def issuer, do: Pluteus.Oidc.config().issuer

  @doc "An identity subject that no other test uses."
  def a_subject(name \\ "ada"),
    do: "#{name}-#{System.unique_integer([:positive])}@household.test"
end
