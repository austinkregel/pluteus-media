defmodule PluteusWeb.ErrorHTML do
  @moduledoc "Renders the status message of an HTML error template."
  use PluteusWeb, :html

  def render(template, _assigns) do
    Phoenix.Controller.status_message_from_template(template)
  end
end
