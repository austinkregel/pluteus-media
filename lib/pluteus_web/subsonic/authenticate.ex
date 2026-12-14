defmodule PluteusWeb.Subsonic.Authenticate do
  @moduledoc """
  Authenticates a request on the OpenSubsonic surface by app password
  (spec-07 §3.2, §6.1).

  The request must first have come through the proxy; nothing else about it is
  read until then. A client asking for a protocol newer than this server speaks
  is answered 30 before its credential is read.

  An app password is accepted in each place the protocol has for one:

  - in an `X-API-Key` header, where anything else the client sent to authenticate
    with is ignored, since some clients cannot leave those fields empty;
  - as `apiKey`, with no username beside it;
  - as `p` with the username as `u`, written out or in hexadecimal after `enc:`;
  - as `t`, which is `md5(password + salt)`, with the salt as `s` and the username
    as `u`.

  Two of them at once answer error 43 and none of them error 10. A key that is no
  app password answers 44, and a username and app password that do not belong
  together answer 40, which clients take as the cue to ask for them again. A
  revoked app password, and one whose principal is retired, answer the same.

  `getOpenSubsonicExtensions` is answered to a client that has not signed in, and
  any credential sent with it is not read.
  """

  @behaviour Plug

  import Plug.Conn

  alias Pluteus.Principals
  alias PluteusWeb.ForwardAuth
  alias PluteusWeb.Problem
  alias PluteusWeb.Subsonic.Response

  # The protocol has a client read this before it signs in, to learn how it may.
  @public ~w(getOpenSubsonicExtensions getOpenSubsonicExtensions.view)

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    if ForwardAuth.from_proxy?(conn) do
      case protocol(conn.params["v"]) do
        :ok -> admit(conn)
        {:refuse, code, message} -> refuse(conn, code, message)
      end
    else
      conn
      |> Problem.send(401, %{
        type: Problem.type("unauthenticated"),
        title: "unauthenticated",
        detail: "the request did not come through the authenticating proxy"
      })
      |> halt()
    end
  end

  defp admit(%Plug.Conn{path_params: %{"endpoint" => endpoint}} = conn) when endpoint in @public,
    do: conn

  defp admit(conn), do: authenticate(conn, credential(conn))

  # spec-07 §6.8: a client asking for a version this server does not speak is
  # answered 30, which names the server as the one that must upgrade.
  defp protocol(nil), do: :ok

  defp protocol(asked) do
    if version(asked) <= version(Response.version()),
      do: :ok,
      else: {:refuse, 30, "Incompatible Subsonic REST protocol version. Server must upgrade."}
  end

  defp version(string) do
    string
    |> String.split(".")
    |> Enum.map(fn part ->
      case Integer.parse(part) do
        {number, _rest} -> number
        :error -> 0
      end
    end)
  end

  defp credential(conn) do
    case get_req_header(conn, "x-api-key") do
      [key] -> {:key, key}
      [] -> offered(conn.params)
      _several -> conflicting()
    end
  end

  defp offered(%{"apiKey" => key} = params) do
    if Enum.any?(~w(u p t s), &Map.has_key?(params, &1)),
      do: conflicting(),
      else: {:key, key}
  end

  defp offered(%{"p" => _, "t" => _}), do: conflicting()

  defp offered(%{"u" => username, "p" => password}),
    do: {:username, username, {:password, written_out(password)}}

  defp offered(%{"u" => username, "t" => token, "s" => salt}),
    do: {:username, username, {:token, token, salt}}

  defp offered(%{"u" => _, "t" => _}), do: missing("s")
  defp offered(%{"u" => _}), do: missing("p")
  defp offered(%{"p" => _}), do: missing("u")
  defp offered(%{"t" => _}), do: missing("u")
  defp offered(_params), do: missing("u")

  # A value after `enc:` that is not hexadecimal is taken as written, since a password
  # may begin with those characters.
  defp written_out("enc:" <> hexadecimal = password) do
    case Base.decode16(hexadecimal, case: :mixed) do
      {:ok, written} -> written
      :error -> password
    end
  end

  defp written_out(password), do: password

  defp conflicting, do: {:refuse, 43, "Multiple conflicting authentication mechanisms provided"}

  defp missing(parameter), do: {:refuse, 10, "Required parameter is missing: #{parameter}"}

  defp authenticate(conn, {:refuse, code, message}), do: refuse(conn, code, message)

  defp authenticate(conn, {:key, key}) do
    case Principals.for_app_password(key) do
      {:ok, signed_in} -> acting_as(conn, signed_in)
      {:error, :invalid} -> refuse(conn, 44, "Invalid API key")
    end
  end

  defp authenticate(conn, {:username, username, proof}) do
    case Principals.for_username(username, proof) do
      {:ok, signed_in} -> acting_as(conn, signed_in)
      {:error, :invalid} -> refuse(conn, 40, "Wrong username or password")
    end
  end

  # An app password names one credential, and the request acts as that credential's
  # principal and no other (spec-07 §3.3). What the request may do is recorded on the
  # credential (spec-06 §4.2).
  defp acting_as(conn, %{principal: principal, device: device, credential: credential}) do
    conn
    |> assign(:principal, principal)
    |> assign(:device, device)
    |> assign(:credential, credential)
  end

  defp refuse(conn, code, message), do: conn |> Response.error(code, message) |> halt()
end
