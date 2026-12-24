defmodule PluteusWeb.ErrorHTML do
  @moduledoc "The page an HTML request is answered with when it fails, stating its status."
  use PluteusWeb, :html

  def render(template, assigns) do
    assigns = Map.put(assigns, :state, state(template))

    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{@state}</title>
        <link rel="stylesheet" href={~p"/assets/css/app.css"} />
      </head>
      <body class="bg-surface-base text-on-surface-strong">
        <main class="mx-auto max-w-measure px-4 py-10 sm:px-6">
          <h1 class="text-title-sm font-semibold text-on-surface-strong">{@state}</h1>
        </main>
      </body>
    </html>
    """
  end

  defp state(template) do
    template
    |> Phoenix.Controller.status_message_from_template()
    |> String.capitalize()
  end
end
