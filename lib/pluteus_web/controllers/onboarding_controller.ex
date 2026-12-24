defmodule PluteusWeb.OnboardingController do
  @moduledoc "Claims the one-time onboarding secret for the first Administrator."

  use PluteusWeb, :controller

  alias Pluteus.Onboarding
  alias PluteusWeb.Problem

  def new(conn, _params) do
    if Onboarding.onboarded?(), do: absent(conn), else: ask(conn, [])
  end

  def create(conn, %{"secret" => secret}) do
    case Onboarding.claim(secret, conn.assigns.identity) do
      {:ok, _principals} -> redirect(conn, to: ~p"/")
      {:error, :already_onboarded} -> absent(conn)
      {:error, reason} -> conn |> put_status(403) |> ask([said(reason)])
    end
  end

  defp ask(conn, errors),
    do: render(conn, :new, page_title: "First Administrator", errors: errors)

  defp absent(conn), do: Problem.send(conn, 404, %{type: "about:blank", title: "Not Found"})

  defp said(:wrong_secret), do: "Wrong secret"
  defp said(:no_secret_issued), do: "No secret issued"
end
