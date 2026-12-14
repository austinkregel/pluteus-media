defmodule PluteusWeb.Layouts do
  @moduledoc """
  Layout components wrapping every rendered page.

  `root.html.heex` carries the HTML document shell and is rendered once per
  request, outside the LiveView lifecycle, so its contents do not re-render on
  live updates. A.10.1 requires the context attributes live on the document root
  for the same reason: they sit outside the region the server patches, so they
  survive navigation.
  """
  use PluteusWeb, :html

  embed_templates "layouts/*"

  @doc """
  Shows the notice group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of the notice container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id}>
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title="We can't find the internet"
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.icon name="hero-arrow-path-micro" class="ms-1 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title="Something went wrong!"
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        Attempting to reconnect
        <.icon name="hero-arrow-path-micro" class="ms-1 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  The five context modifiers A.1.6 declares, and the contexts each admits.

  The order is the resolver's `resolutionOrder`.

  `system` is offered only where a media feature exists: theme, contrast and motion.
  Density and distance are chosen outright.
  """
  @spec modifiers() :: [{String.t(), [String.t()]}]
  def modifiers do
    [
      {"theme", ~w(system dark light)},
      {"contrast", ~w(system normal more)},
      {"motion", ~w(system full reduced)},
      {"density", ~w(comfortable compact)},
      {"distance", ~w(near far)}
    ]
  end

  @doc """
  Puts a principal's contexts on the document root, so the first paint is right.

  Two attributes per modifier where the intent is an outright choice, one where it is
  `system`. A.10.1 requires both the resolved value and the intent. The server resolves
  every intent except `system`, which a media feature decides in the browser.

  A `system` intent renders `data-<modifier>-intent` and no `data-<modifier>`. The
  stylesheet's fallbacks are scoped `:root:not([data-<modifier>])`.

  An outright intent renders both, including where it names the default context. The
  attribute overrides a media query: `data-theme="dark"` on a machine set to light.

  `data-stored` names the modifiers the store answers for. `data-declared` names the one
  the device declares. Both are absent until it has one (§4.4).
  """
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

  @doc """
  Renders the controls for A.1.6's five context modifiers.

  Each is a radio group (A.9.4).

  The buttons write the resolved value and the intent onto the document root.

  A stored modifier's pressed state is rendered on the server. The script sets the
  pressed state of any other modifier once the document exists.
  """
  attr :contexts, :map,
    required: true,
    doc: "the intent each stored modifier carries, as `PluteusWeb.Contexts` assembles it"

  # Focus restoration (§17.7) keys on the control's identity. The chrome draws this set in
  # two places, so each carries its own `at`.
  attr :at, :string, default: "page", doc: "which of the page's control sets this is"

  def context_controls(assigns) do
    assigns = assign(assigns, :modifiers, modifiers())

    ~H"""
    <div class="flex flex-col gap-4">
      <fieldset :for={{modifier, contexts} <- @modifiers} class="flex flex-wrap items-center gap-3">
        <legend class="sr-only">{modifier}</legend>
        <span class="w-20 shrink-0 text-body-sm text-on-surface-muted">{modifier}</span>
        <div class="flex flex-wrap gap-2" role="group" aria-label={modifier}>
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
            <%!-- A.8.3's separate indicator: the edge alone is one system colour among
                  others under forced colours, and the glyph is not. --%>
            <.icon name="hero-check-circle-micro" class="hidden shrink-0 group-aria-pressed:block" />
            {context}
          </button>
        </div>
      </fieldset>
    </div>
    """
  end
end
