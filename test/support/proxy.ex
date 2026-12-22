defmodule Pluteus.Proxy do
  @moduledoc "The authenticating proxy, for a browser driven by a test."

  @behaviour Plug

  @subject_cookie "pluteus_dev_subject"

  @doc "The subject asserted for a request that names none."
  @spec default_subject() :: String.t()
  def default_subject, do: "browser@household.test"

  @doc "The cookie a request sets to be somebody else."
  @spec subject_cookie() :: String.t()
  def subject_cookie, do: @subject_cookie

  @doc "The port the endpoint's configuration names."
  @spec port() :: pos_integer()
  def port do
    :pluteus
    |> Application.fetch_env!(PluteusWeb.Endpoint)
    |> Keyword.fetch!(:http)
    |> Keyword.fetch!(:port)
  end

  @doc "Where a browser reaches the interface."
  @spec url(String.t()) :: String.t()
  def url(path \\ "/"), do: "http://127.0.0.1:#{port()}#{path}"

  @impl Plug
  def init(_opts), do: PluteusWeb.Endpoint.init([])

  @impl Plug
  def call(conn, endpoint) do
    config = Application.fetch_env!(:pluteus, PluteusWeb.ForwardAuth)
    conn = Plug.Conn.fetch_cookies(conn)

    conn
    |> Plug.Conn.put_req_header(
      Keyword.fetch!(config, :secret_header),
      Keyword.fetch!(config, :secret)
    )
    |> Plug.Conn.put_req_header(
      Keyword.fetch!(config, :subject_header),
      conn.cookies[@subject_cookie] || default_subject()
    )
    |> PluteusWeb.Endpoint.call(endpoint)
  end
end
