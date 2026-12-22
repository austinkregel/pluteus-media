defmodule PluteusWeb.SurfaceController do
  @moduledoc "Asks which surface the interface is rendered on, and records the answer."

  use PluteusWeb, :controller

  alias PluteusWeb.Surface

  @said %{
    "near" => {"Close up", "Phone, tablet, laptop or desk monitor"},
    "far" => {"Across the room", "Television or projector"}
  }

  def ask(conn, params) do
    render(conn, :ask,
      page_title: "Which screen is this?",
      return_to: local(params["return_to"]),
      choices: for(distance <- Surface.contexts(), do: choice(distance))
    )
  end

  def declare(conn, %{"distance" => distance} = params) do
    conn
    |> Surface.declare(distance)
    |> redirect(to: local(params["return_to"]))
  end

  defp choice(distance) do
    {said, how} = Map.fetch!(@said, distance)

    {distance, said, how}
  end

  defp local("/" <> rest), do: "/" <> String.replace_prefix(rest, "/", "")
  defp local(_elsewhere_or_absent), do: "/"
end
