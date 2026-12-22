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

  @doc "A request as the authenticating proxy forwards it, carrying a subject."
  def through_proxy(conn, subject) do
    config = Application.fetch_env!(:pluteus, PluteusWeb.ForwardAuth)

    conn
    |> Plug.Conn.put_req_header(
      Keyword.fetch!(config, :secret_header),
      Keyword.fetch!(config, :secret)
    )
    |> Plug.Conn.put_req_header(Keyword.fetch!(config, :subject_header), subject)
  end

  @doc "A request as the proxy forwards it, carrying no identity."
  def via_proxy(conn) do
    config = Application.fetch_env!(:pluteus, PluteusWeb.ForwardAuth)

    Plug.Conn.put_req_header(
      conn,
      Keyword.fetch!(config, :secret_header),
      Keyword.fetch!(config, :secret)
    )
  end

  @doc "A request from a device that has declared its surface."
  def on_a_surface(conn, distance \\ "near") do
    Plug.Test.put_req_cookie(conn, PluteusWeb.Surface.cookie(), distance)
  end

  @doc "A connected mount whose socket carries another principal's headers."
  def on_a_socket_as(conn, subject) do
    Plug.Conn.put_private(
      conn,
      :live_view_connect_info,
      through_proxy(Phoenix.ConnTest.build_conn(), subject)
    )
  end

  @doc "A name between FIRST STRONG ISOLATE and POP DIRECTIONAL ISOLATE."
  def isolated(name), do: <<0x2068::utf8>> <> name <> <<0x2069::utf8>>

  @doc "The configured issuer of the proxy's identities."
  def issuer,
    do: Keyword.fetch!(Application.fetch_env!(:pluteus, PluteusWeb.ForwardAuth), :issuer)

  @doc "An identity subject that no other test uses."
  def a_subject(name \\ "ada"),
    do: "#{name}-#{System.unique_integer([:positive])}@household.test"
end
