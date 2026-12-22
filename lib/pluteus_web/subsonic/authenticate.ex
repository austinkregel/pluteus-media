defmodule PluteusWeb.Subsonic.Authenticate do
  @moduledoc "Authenticates an OpenSubsonic request by app password."

  @behaviour Plug

  import Plug.Conn

  alias Pluteus.Principals
  alias PluteusWeb.ForwardAuth
  alias PluteusWeb.Problem
  alias PluteusWeb.Subsonic.Response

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

  defp acting_as(conn, %{principal: principal, device: device, credential: credential}) do
    conn
    |> assign(:principal, principal)
    |> assign(:device, device)
    |> assign(:credential, credential)
  end

  defp refuse(conn, code, message), do: conn |> Response.error(code, message) |> halt()
end
