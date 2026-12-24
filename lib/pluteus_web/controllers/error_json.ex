defmodule PluteusWeb.ErrorJSON do
  @moduledoc "Renders the status message of a JSON error template."

  def render(template, _assigns) do
    %{errors: %{detail: Phoenix.Controller.status_message_from_template(template)}}
  end
end
