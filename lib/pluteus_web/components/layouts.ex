defmodule PluteusWeb.Layouts do
  @moduledoc "The layouts that wrap every rendered page."

  use PluteusWeb, :html

  embed_templates "layouts/*"

  @doc "Shows the notice group."
  attr :flash, :map, required: true, doc: "the flash messages"
  attr :id, :string, default: "flash-group", doc: "the id of the notice container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id}>
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="Not connected"
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Reconnecting <.icon name="hero-arrow-path-micro" class="ms-1 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Server error"
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Reconnecting <.icon name="hero-arrow-path-micro" class="ms-1 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc "The five context modifiers and the contexts each admits."
  @spec modifiers() :: [{String.t(), [String.t()]}]
  def modifiers do
    [
      {"theme", ~w(system dark light)},
      {"contrast", ~w(system normal more)},
      {"motion", ~w(system full reduced)},
      {"density", ~w(system comfortable compact)},
      {"distance", ~w(near far)}
    ]
  end

  @doc "The document root attributes for a principal's contexts."
  @spec context_attributes(%{String.t() => String.t()}, String.t() | nil) ::
          [{String.t(), String.t()}]
  def context_attributes(contexts, distance) do
    stored = contexts |> Map.keys() |> Enum.sort()

    intents =
      Enum.flat_map(stored, fn modifier ->
        intent = Map.fetch!(contexts, modifier)

        [{"data-#{modifier}-intent", intent} | resolved(modifier, intent)]
      end)

    named = if stored == [], do: [], else: [{"data-stored", Enum.join(stored, " ")}]

    named ++ intents ++ declaration(distance)
  end

  defp declaration(nil), do: []
  defp declaration(distance), do: [{"data-declared", "distance"}, {"data-distance", distance}]

  defp resolved(_modifier, "system"), do: []
  defp resolved(modifier, intent), do: [{"data-#{modifier}", intent}]

  @doc "The controls for the context modifiers."
  attr :contexts, :map,
    required: true,
    doc: "the intent each stored modifier carries"

  attr :at, :string, default: "page", doc: "which of the page's control sets this is"

  def context_controls(assigns) do
    assigns = assign(assigns, :modifiers, modifiers())

    ~H"""
    <div class="flex flex-col gap-4">
      <fieldset :for={{modifier, contexts} <- @modifiers} class="flex flex-wrap items-center gap-3">
        <legend class="sr-only">{String.capitalize(modifier)}</legend>
        <span aria-hidden="true" class="w-20 shrink-0 text-body-sm text-on-surface-muted">
          {String.capitalize(modifier)}
        </span>
        <div class="flex flex-wrap gap-2">
          <button
            :for={context <- contexts}
            type="button"
            id={"#{@at}-context-#{modifier}-#{context}"}
            class={[
              "group inline-flex items-center gap-1 rounded-md px-3 text-body-sm min-h-target-touch",
              "border-[length:var(--sys-border-width-component)]",
              "bg-fill-subtle hover:bg-fill-subtle-strong text-on-surface-strong",
              "border-border-component hover:border-border-component-strong",
              "aria-pressed:border-border-strong",
              "transition-colors duration-[var(--sys-motion-duration-state)] ease-standard"
            ]}
            data-modifier={modifier}
            data-context={context}
            aria-pressed={to_string(Map.get(@contexts, modifier) == context)}
          >
            <.icon name="hero-check-circle-micro" class="hidden shrink-0 group-aria-pressed:block" />
            {String.capitalize(context)}
          </button>
        </div>
      </fieldset>
    </div>
    """
  end
end
