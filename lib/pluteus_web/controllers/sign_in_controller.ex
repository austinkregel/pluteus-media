defmodule PluteusWeb.SignInController do
  @moduledoc "Sends a browser to the provider to sign in or out, and receives it back."

  use PluteusWeb, :controller

  require Logger

  alias Pluteus.Oidc
  alias Pluteus.Principals
  alias Pluteus.Principals.Principal
  alias PluteusWeb.Endpoint
  alias PluteusWeb.ReturnTo
  alias PluteusWeb.Session

  @attempt "pluteus_sign_in_"
  @attempt_seconds 600

  def new(conn, params) do
    case Oidc.depart(Oidc.config(), Oidc.Provider, Endpoint.url()) do
      {:ok, url, attempt} ->
        conn
        |> put_resp_cookie(
          @attempt <> attempt.state,
          Map.put(attempt, :return_to, ReturnTo.local(params["return_to"])),
          attempt_options() ++ [max_age: @attempt_seconds]
        )
        |> redirect(external: url)

      {:error, reason} ->
        failed(conn, 503, reason)
    end
  end

  def callback(conn, %{"state" => state} = params) when is_binary(state) do
    name = @attempt <> state
    conn = fetch_cookies(conn, encrypted: [name])

    case conn.cookies[name] do
      %{state: ^state} = attempt ->
        conn |> delete_resp_cookie(name, attempt_options()) |> returned(attempt, params)

      _none ->
        failed(conn, 400, :expired)
    end
  end

  def callback(conn, _params), do: failed(conn, 400, :expired)

  def delete(conn, _params) do
    id_token = Session.id_token(get_session(conn))
    conn = Session.finish(conn)

    case id_token && Oidc.leave(Oidc.config(), Oidc.Provider, Endpoint.url(), id_token) do
      nil ->
        redirect(conn, to: ~p"/auth/signed-out")

      {:ok, url} ->
        redirect(conn, external: url)

      {:error, reason} ->
        Logger.error("signing out at #{Oidc.config().issuer} failed: #{inspect(reason)}")

        conn
        |> put_status(503)
        |> render(:signed_out, page_title: "Signed out", still_at: provider())
    end
  end

  def signed_out(conn, _params),
    do: render(conn, :signed_out, page_title: "Signed out", still_at: nil)

  defp returned(conn, _attempt, %{"error" => error} = params),
    do: failed(conn, 403, {:refused, error, params["error_description"]})

  defp returned(conn, attempt, %{"code" => code}) when is_binary(code) do
    case Oidc.arrive(Oidc.config(), Oidc.Provider, Endpoint.url(), code, attempt) do
      {:ok, arrival} -> admitted(conn, attempt, arrival)
      {:error, reason} -> failed(conn, 502, reason)
    end
  end

  defp returned(conn, _attempt, _params), do: failed(conn, 400, :no_code)

  defp admitted(conn, attempt, arrival) do
    case Principals.admit(arrival.issuer, arrival.subject, arrival.email) do
      %Principal{retired_at: nil} ->
        conn |> Session.start(arrival) |> redirect(to: attempt.return_to)

      %Principal{} ->
        failed(conn, 403, :retired)
    end
  end

  defp failed(conn, status, reason) do
    Logger.error("signing in through #{Oidc.config().issuer} failed: #{inspect(reason)}")

    conn
    |> put_status(status)
    |> render(:failed, page_title: "Not signed in", provider: provider(), reason: said(reason))
  end

  defp said(:expired), do: "Sign-in expired"
  defp said(:retired), do: "Removed from this household"
  defp said(:no_code), do: "No code from the provider"
  defp said(:no_id_token), do: "No ID token from the provider"
  defp said(:provider_not_ready), do: "Provider not reached yet"
  defp said({:refused, error, nil}), do: error
  defp said({:refused, error, description}), do: "#{error}: #{description}"
  defp said(reason), do: inspect(reason)

  defp provider, do: URI.parse(Oidc.config().issuer).host

  defp attempt_options do
    [
      encrypt: true,
      path: "/auth/callback",
      same_site: "Lax",
      http_only: true,
      secure: Session.secure?()
    ]
  end
end
