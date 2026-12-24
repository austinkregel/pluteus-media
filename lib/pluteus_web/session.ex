defmodule PluteusWeb.Session do
  @moduledoc "Who a browser's session says is signed in, and until when."

  import Plug.Conn

  alias Pluteus.Oidc
  alias Pluteus.Principals
  alias Pluteus.Principals.Principal

  @cookie "_pluteus_key"
  @held "signed_in"
  @live "live_socket_id"

  @options [
    store: :cookie,
    key: @cookie,
    signing_salt: "+frTnZP5",
    encryption_salt: "q8Zk1VtN",
    same_site: "Lax",
    secure: Application.compile_env!(:pluteus, :secure_cookies)
  ]

  @doc "How the session cookie is kept."
  @spec options() :: keyword()
  def options, do: @options

  @doc "The name of the session cookie."
  @spec cookie() :: String.t()
  def cookie, do: @cookie

  @doc "Whether cookies are sent over HTTPS alone."
  @spec secure?() :: boolean()
  def secure?, do: Keyword.fetch!(@options, :secure)

  @doc "Starts a session for whom the provider says signed in, dropping any before it."
  @spec start(Plug.Conn.t(), Oidc.arrival()) :: Plug.Conn.t()
  def start(conn, arrival) do
    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> put_session(@held, held(arrival, System.os_time(:second)))
    |> put_session(@live, "sessions:" <> Ecto.UUID.generate())
  end

  @doc "Ends a session and disconnects every socket opened under it."
  @spec finish(Plug.Conn.t()) :: Plug.Conn.t()
  def finish(conn) do
    if live = get_session(conn, @live),
      do: PluteusWeb.Endpoint.broadcast!(live, "disconnect", %{})

    configure_session(conn, drop: true)
  end

  @doc "The principal a session is signed in as."
  @spec principal(%{String.t() => term()}) ::
          {:ok, Principal.t()} | {:error, :signed_out | :retired}
  def principal(session) do
    case identity(session) do
      nil -> {:error, :signed_out}
      {issuer, subject} -> issuer |> Principals.principal_for(subject) |> served()
    end
  end

  @doc "The `(issuer, subject)` pair a session is signed in as, while it lasts."
  @spec identity(%{String.t() => term()}) :: {String.t(), String.t()} | nil
  def identity(%{@held => %{"issuer" => issuer, "subject" => subject, "at" => at}}) do
    if issuer == Oidc.config().issuer and System.os_time(:second) < at + Oidc.session_seconds(),
      do: {issuer, subject}
  end

  def identity(_signed_out), do: nil

  @doc "The provider's token a session was started from."
  @spec id_token(%{String.t() => term()}) :: String.t() | nil
  def id_token(session), do: get_in(session, [@held, "id_token"])

  @doc "The topic that disconnects a session's sockets."
  @spec live_socket_id(%{String.t() => term()}) :: String.t() | nil
  def live_socket_id(session), do: session[@live]

  @doc "The session cookie's value for an arrival, as a browser would hold it."
  @spec minted(Oidc.arrival(), integer()) :: String.t()
  def minted(arrival, at \\ System.os_time(:second)) do
    secret = Application.fetch_env!(:pluteus, PluteusWeb.Endpoint)[:secret_key_base]

    :get
    |> Plug.Test.conn("/")
    |> Map.replace!(:secret_key_base, secret)
    |> Plug.Session.call(Plug.Session.init(@options))
    |> fetch_session()
    |> put_session(@held, held(arrival, at))
    |> send_resp(200, "")
    |> Map.fetch!(:resp_cookies)
    |> get_in([@cookie, :value])
  end

  defp held(arrival, at) do
    %{
      "issuer" => arrival.issuer,
      "subject" => arrival.subject,
      "id_token" => arrival.id_token,
      "at" => at
    }
  end

  defp served(nil), do: {:error, :signed_out}
  defp served(%Principal{retired_at: nil} = principal), do: {:ok, principal}
  defp served(%Principal{}), do: {:error, :retired}
end
