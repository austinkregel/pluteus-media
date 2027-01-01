defmodule PluteusWeb.Findings.Parts do
  @moduledoc "The rows, files and footers the findings pages are built from."

  use PluteusWeb, :html

  import PluteusWeb.Performance.Charts, only: [share_bar: 1]

  alias Pluteus.Findings
  alias Pluteus.Ingest.Affects
  alias PluteusWeb.Findings.Affected
  alias PluteusWeb.Findings.Groups
  alias PluteusWeb.Performance.Figures

  @doc "The rule above a row."
  @spec ruled() :: String.t()
  def ruled, do: "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"

  @doc "The classes of a row: stacked on a narrow page, in columns on a wide one."
  @spec row() :: String.t()
  def row do
    "#{ruled()} first:border-t-0 relative grid min-h-control-height items-center gap-x-4 gap-y-1 px-4 py-2 text-body-sm"
  end

  @doc "The classes of a row that is a link as a whole."
  @spec linked_row() :: String.t()
  def linked_row, do: "#{row()} hover:bg-fill-subtle-strong"

  attr :class, :any, required: true, doc: "the columns the rows beneath are in"
  slot :inner_block, required: true

  def columns(assigns) do
    ~H"""
    <div
      aria-hidden="true"
      class={[
        "grid items-center gap-x-4 px-4 py-2 text-caption text-on-surface-muted max-md:hidden",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle",
        @class
      ]}
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, required: true
  attr :shown, :integer, required: true
  attr :of, :integer, required: true
  attr :said, :string, default: nil, doc: "what the whole amounts to"
  attr :event, :string, required: true
  attr :value, :any, default: nil
  slot :inner_block, doc: "what stands beside Show more"

  def more(assigns) do
    ~H"""
    <div
      :if={(@shown < @of or @said) || @inner_block != []}
      class={[
        ruled(),
        "flex flex-wrap items-center justify-between gap-x-3 gap-y-2 px-4 py-2 text-body-sm text-on-surface-muted"
      ]}
    >
      <span id={"#{@id}-shown"} class="tabular-nums">
        {Figures.count(@shown)} of {Figures.count(@of)}{@said}
      </span>
      <span class="flex flex-wrap gap-2">
        {render_slot(@inner_block)}
        <.button
          :if={@shown < @of}
          type="button"
          id={"#{@id}-more"}
          phx-click={@event}
          phx-value-of={@value}
        >
          Show more
        </.button>
      </span>
    </div>
    """
  end

  attr :decided, :map, required: true

  def decided(assigns) do
    ~H"""
    <div
      id="findings-decided"
      class={[
        "flex flex-wrap items-center gap-3 rounded-md px-4 py-2",
        "bg-surface-subtle border-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <.icon name="hero-check-circle-mini" class="shrink-0 text-on-surface-muted" />
      <p class="min-w-0 grow basis-40 wrap-anywhere text-body-sm text-on-surface-strong">
        {@decided.said}
      </p>
      <.button
        :if={@decided.at}
        id="findings-decided-open"
        navigate={@decided.at}
        class="shrink-0"
      >
        {@decided.opened}
      </.button>
    </div>
    """
  end

  attr :part, :integer, required: true
  attr :whole, :integer, required: true

  def part(assigns) do
    ~H"""
    <span aria-hidden="true" class="flex items-center max-md:hidden">
      <.share_bar took={@part} all={@whole} />
    </span>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true, doc: "a row of `Pluteus.Findings`"
  attr :affected, :list, required: true
  attr :holdings, :map, required: true
  attr :at, :string, required: true
  attr :within, :boolean, default: false, doc: "whether the address is on the page that shows it"

  def file(assigns) do
    {name, place} = named(assigns.row, assigns.affected, assigns.holdings)

    assigns =
      assign(assigns,
        name: name,
        place: place,
        to: if(assigns.within, do: [patch: assigns.at], else: [navigate: assigns.at])
      )

    ~H"""
    <span class="flex min-w-0 flex-col">
      <.link
        id={@id}
        {@to}
        class="text-on-surface-strong after:absolute after:inset-0 hover:underline"
      >
        <bdi class="wrap-anywhere">{@name}</bdi>
      </.link>
      <bdi :if={@place} class="text-caption wrap-anywhere text-on-surface-muted">{@place}</bdi>
    </span>
    """
  end

  @doc "The file a finding is about and where it lies, or what else the finding is about."
  @spec named(Findings.row(), [Affects.affected()], Affected.holdings()) ::
          {String.t(), String.t() | nil}
  def named(%{file: file} = row, _affected, _holdings) when is_binary(file),
    do: {file, place(row)}

  def named(%{finding: finding}, [], _holdings), do: {Groups.title(finding.kind), nil}

  def named(_row, [first | rest], holdings) do
    place = with [_ | _] <- rest, do: Enum.map_join(rest, " · ", &Affected.said(&1, holdings))
    {Affected.said(first, holdings), if(place != [], do: place)}
  end

  defp place(%{library: library, folder: "."}), do: library || "Inbox"

  defp place(%{library: library, folder: folder}),
    do: Enum.join([library || "Inbox", folder], "/")
end
