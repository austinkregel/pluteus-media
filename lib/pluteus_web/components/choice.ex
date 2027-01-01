defmodule PluteusWeb.Choice do
  @moduledoc "One choice in a set a person picks one of, with its label and what picking it says."

  use PluteusWeb, :html

  attr :id, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, required: true
  attr :checked, :boolean, required: true
  attr :disabled, :boolean, default: false
  attr :label, :string, required: true
  attr :said, :string, default: nil, doc: "what picking it says or does"

  slot :inner_block, doc: "the field the choice asks for once picked"

  def choice(assigns) do
    ~H"""
    <div
      id={"#{@id}-row"}
      class={[
        "flex flex-col rounded-md pe-3",
        @checked &&
          "bg-fill-subtle-strong ps-3 border-s-[length:var(--sys-border-width-component)] border-border-strong",
        !@checked && "ps-[calc(var(--spacing)*3+var(--sys-border-width-component))]"
      ]}
    >
      <label
        for={@id}
        class={[
          "flex min-h-control-height items-start gap-2 py-2",
          @said && "min-h-14",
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
        <span class="flex min-w-0 grow flex-col gap-0.5 break-words">
          <span
            dir="auto"
            class={[
              "max-w-full self-start text-body-md",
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
      <div :if={@checked and @inner_block != []} class="ps-6 pb-3">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
