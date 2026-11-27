defmodule PluteusWeb.Finder do
  @moduledoc """
  The house finder: a field, what it found said beside it, and each thing found a
  button, on the house `Finder` hook (`assets/js/app.js`).

  The arrows move between the field and what it found, Escape goes back to the field,
  and while the field holds text the offers were not found for, they are inert and the
  line beneath says it is looking. What was found is said beside the field and announced
  by the page ([spec-10] §17.7), so a person typing is told without leaving the field.

  One component rather than one per page that raises a pair, because the markup is the
  contract the hook reads (`data-found`, `data-found-words`, `data-looking`, `data-offers`,
  `data-offer`) and two copies of a contract drift.

  Each offer is `%{id, name, said, refused}`: the name it is known by, the line that tells
  it from others of that name, and the reason it cannot be chosen, where there is one. An
  offer refused is offered disabled with its reason as its description, so a person
  learns why rather than finding the thing missing.
  """

  use PluteusWeb, :html

  attr :id, :string, required: true, doc: "the prefix every id in the finder carries"

  attr :state, :map,
    required: true,
    doc: "what was typed, what the offers were found for, the offers, and what was found"

  attr :change, :string, required: true, doc: "the event the field sends as it changes"
  attr :choose, :string, required: true, doc: "the event an offer sends, with its id"
  attr :cancel, JS, required: true, doc: "what Cancel does"
  attr :looking, :string, required: true, doc: "what the line says while it looks"
  attr :offered, :string, required: true, doc: "the accessible name of the offers' list"
  attr :explained, :string, required: true, doc: "what choosing one does"

  attr :unready, :string,
    default: nil,
    doc: "why nothing can be chosen yet, where something above the field must be first"

  slot :question, required: true, doc: "the field's label"
  slot :inner_block, doc: "what must be answered before the field, where anything must be"

  def finder(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="Finder"
      class={[
        "flex min-w-0 max-w-measure flex-col gap-3 rounded-md bg-surface-raised p-4",
        "border-[length:var(--sys-border-width-component)] border-border-strong"
      ]}
    >
      {render_slot(@inner_block)}

      <.form
        for={%{}}
        as={:finding}
        id={"#{@id}-form"}
        phx-change={@change}
        phx-submit={@change}
        class="flex flex-col gap-2"
      >
        <label for={"#{@id}-find"} class="text-body-md font-medium text-on-surface-strong">
          {render_slot(@question)}
        </label>
        <input
          id={"#{@id}-find"}
          type="search"
          name="typed"
          value={@state.typed}
          data-found={@state.found}
          aria-describedby={"#{@id}-found"}
          autocomplete="off"
          phx-debounce="200"
          phx-mounted={JS.focus()}
          dir="auto"
          class={[
            "min-h-target-touch w-full rounded-md bg-fill-subtle px-4 text-body-md text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)] border-border-strong"
          ]}
        />
        <span id={"#{@id}-found"} class="text-body-sm text-on-surface-muted">
          <span data-found-words>{@state.said}</span>
          <span data-looking hidden>{@looking}</span>
        </span>
      </.form>

      <p
        :if={@unready && @state.offers != []}
        id={"#{@id}-unready"}
        class="text-body-sm text-on-surface-muted"
      >
        {@unready}
      </p>

      <ul
        :if={@state.offers != []}
        id={"#{@id}-offers"}
        data-offers
        aria-label={@offered}
        class={[
          "flex flex-col gap-0.5 rounded-lg bg-surface-overlay p-1",
          "border-[length:var(--sys-border-width-component)] border-border-strong",
          "aria-busy:opacity-60"
        ]}
      >
        <li :for={offer <- @state.offers}>
          <button
            type="button"
            id={"#{@id}-offer-#{offer.id}"}
            data-offer
            phx-click={@choose}
            phx-value-id={offer.id}
            disabled={offer.refused != nil or @unready != nil}
            aria-describedby={
              if offer.refused == nil and @unready,
                do: "#{@id}-unready #{@id}-offer-#{offer.id}-said",
                else: "#{@id}-offer-#{offer.id}-said"
            }
            class={[
              "flex min-h-target-touch w-full min-w-0 flex-col gap-0.5 rounded-md px-3 py-2 text-start",
              "hover:bg-fill-subtle-strong disabled:pointer-events-none"
            ]}
          >
            <bdi class={[
              "break-words text-body-md",
              if(offer.refused, do: "text-on-surface-muted", else: "text-on-surface-strong")
            ]}>
              {offer.name}
            </bdi>
            <span
              id={"#{@id}-offer-#{offer.id}-said"}
              class="break-words text-body-sm text-on-surface-muted"
            >
              {offer.refused || offer.said}
            </span>
          </button>
        </li>
      </ul>

      <div class="flex flex-wrap items-center gap-3">
        <p class="grow text-body-sm text-on-surface-muted">{@explained}</p>
        <.button type="button" id={"#{@id}-cancel"} phx-click={@cancel} variant="bare">
          Cancel
        </.button>
      </div>
    </div>
    """
  end
end
