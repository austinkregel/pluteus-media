defmodule PluteusWeb.Choice do
  @moduledoc """
  One of a set of choices a person makes by picking one: a native radio with its label
  and, beneath it, what picking it says or does.

  A native radio carries its own state under forced colours, which is what A.2.7 asks of a
  chosen state. The engaged ground and the strong starting edge are the chosen row's alone, so
  the row reads as chosen at a glance as well, and the rows beside it keep their text where
  it would be with the edge, so nothing moves when another is picked.
  """

  use PluteusWeb, :html

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, required: true
  attr :checked, :boolean, required: true
  attr :disabled, :boolean, default: false
  attr :label, :string, required: true
  attr :said, :string, default: nil, doc: "what picking it says or does; none for a bare choice"

  def choice(assigns) do
    ~H"""
    <label
      for={@id}
      class={[
        "flex min-h-target-touch items-start gap-2 rounded-md py-2 pe-3",
        @said && "min-h-14",
        @checked &&
          "bg-fill-subtle-strong ps-3 border-s-[length:var(--sys-border-width-component)] border-border-strong",
        !@checked && "ps-[calc(var(--spacing)*3+var(--sys-border-width-component))]",
        if(@disabled, do: "cursor-not-allowed", else: "cursor-pointer")
      ]}
    >
      <input
        type="radio"
        id={@id}
        name={@name}
        value={@value}
        checked={@checked}
        disabled={@disabled}
        aria-describedby={@said && "#{@id}-said"}
        class="mt-1 size-4 shrink-0 accent-[color:var(--sys-color-fill-solid)]"
      />
      <span class="flex grow flex-col gap-0.5">
        <%!-- A label is often a name — a set's, or one a pair may keep — so it takes its
              direction from what it says ([spec-10] §7). --%>
        <span
          dir="auto"
          class={[
            "text-body-md",
            if(@disabled, do: "text-on-surface-muted", else: "text-on-surface-strong")
          ]}
        >
          {@label}
        </span>
        <span :if={@said} id={"#{@id}-said"} class="text-body-sm text-on-surface-muted">
          {@said}
        </span>
      </span>
    </label>
    """
  end
end
