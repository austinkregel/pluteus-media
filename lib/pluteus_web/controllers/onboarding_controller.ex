defmodule PluteusWeb.OnboardingController do
  @moduledoc "Claims the one-time onboarding secret for the first Administrator."

  use PluteusWeb, :controller

  alias Pluteus.Onboarding
  alias PluteusWeb.Problem

  def create(conn, %{"secret" => secret}) do
    case Onboarding.claim(secret, conn.assigns.identity) do
      {:ok, %{administrator: administrator}} ->
        conn |> put_status(201) |> json(%{administrator: administrator.id})

      {:error, :already_onboarded} ->
        Problem.send(conn, 404, %{type: "about:blank", title: "Not Found"})

      {:error, reason} ->
        Problem.send(conn, 403, %{
          type: Problem.type("onboarding-refused"),
          title: "Onboarding refused",
          detail: to_string(reason)
        })
    end
  end
end
