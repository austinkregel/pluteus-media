defmodule PluteusWeb.Performance.Charts do
  @moduledoc "The cards, tiles and charts the performance pages are built from."

  use PluteusWeb, :html

  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Performance.Reading
  alias PluteusWeb.Standing

  @kinds [page: "Pages and requests", app: "Music apps", job: "Jobs", background: "Background"]
  @parts [
    running: "Running queries",
    decoding: "Decoding rows",
    waiting: "Waiting for a connection",
    other: "Pluteus"
  ]

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :said, :string, default: nil, doc: "what stands beside the title"
  attr :class, :any, default: nil
  slot :actions
  slot :inner_block, required: true

  def card(assigns) do
    ~H"""
    <section id={@id} aria-labelledby={"#{@id}-heading"} class={[ground(), @class]}>
      <div class={[
        "flex min-h-12 flex-wrap items-center gap-x-3 gap-y-1 rounded-t-md bg-fill-subtle-strong px-4 py-2",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}>
        <h2
          id={"#{@id}-heading"}
          dir="auto"
          class="text-body-md font-semibold text-on-surface-strong"
        >
          {@title}
        </h2>
        <span :if={@said} id={"#{@id}-said"} class="text-body-sm text-on-surface-muted">{@said}</span>
        <div :if={@actions != []} class="ms-auto flex gap-2">{render_slot(@actions)}</div>
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc "The ground a card is drawn on."
  @spec ground() :: String.t()
  def ground do
    "min-w-0 rounded-md bg-surface-raised border-[length:var(--sys-border-width-hairline)] border-border-subtle"
  end

  attr :id, :string, default: "performance"
  attr :trail, :list, default: [], doc: "each page above this one, as its name and address"
  attr :title, :string, required: true
  slot :facts, required: true
  slot :actions

  def heading(assigns) do
    ~H"""
    <header class="flex flex-wrap items-end justify-between gap-4">
      <div class="min-w-0 grow basis-64">
        <nav :if={@trail != []} aria-label="Breadcrumb">
          <ol class="flex flex-wrap items-center gap-x-2 text-body-sm text-on-surface-muted">
            <li
              :for={{{name, at}, index} <- Enum.with_index(@trail)}
              class="flex items-center gap-x-2"
            >
              <.icon :if={index > 0} name="hero-chevron-right-micro" />
              <.link
                id={"#{@id}-trail-#{index}"}
                navigate={at}
                class="inline-flex min-h-control-height items-center hover:text-on-surface-strong hover:underline"
              >
                {name}
              </.link>
            </li>
          </ol>
        </nav>
        <h1
          id={"#{@id}-title"}
          dir="auto"
          class="w-fit max-w-full break-words text-title-lg font-semibold text-on-surface-strong"
        >
          {@title}
        </h1>
        <div
          id={"#{@id}-facts"}
          class="mt-1 flex flex-wrap items-center gap-x-4 gap-y-1 text-body-sm text-on-surface-muted"
        >
          {render_slot(@facts)}
        </div>
      </div>
      <div :if={@actions != []} class="flex-none">{render_slot(@actions)}</div>
    </header>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :under, :string, default: nil
  attr :to, :string, default: nil
  slot :inner_block

  def tile(%{to: nil} = assigns) do
    ~H"""
    <div id={@id} class={[ground(), "flex flex-col p-4"]}>
      <.tile_figures label={@label} value={@value} under={@under} />
      {render_slot(@inner_block)}
    </div>
    """
  end

  def tile(assigns) do
    ~H"""
    <.link
      id={@id}
      patch={@to}
      class={[ground(), "flex flex-col p-4 hover:bg-fill-subtle-strong"]}
    >
      <.tile_figures label={@label} value={@value} under={@under} />
      {render_slot(@inner_block)}
    </.link>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :under, :string, required: true

  defp tile_figures(assigns) do
    ~H"""
    <span class="text-body-sm text-on-surface-muted">{@label}</span>
    <span class="text-title-md font-semibold tabular-nums text-on-surface-strong">{@value}</span>
    <span :if={@under} class="break-words text-body-sm text-on-surface-muted">{@under}</span>
    """
  end

  attr :took, :integer, required: true
  attr :limit, :integer, required: true

  def meter(assigns) do
    ~H"""
    <span class="mt-2 flex items-center gap-2 text-caption text-on-surface-muted">
      <span class="h-1 min-w-0 grow overflow-hidden rounded-full bg-fill-subtle-strong">
        <span
          class="block h-full rounded-full bg-chart-other forced-color-adjust-none"
          style={Figures.width(@took, @limit)}
        >
        </span>
      </span>
      <span class="shrink-0 tabular-nums">Limit {Figures.tick(@limit)}</span>
    </span>
    """
  end

  attr :kind, :atom, required: true

  def dot(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={["inline-block size-2 shrink-0 rounded-sm", mark(@kind)]}
    >
    </span>
    """
  end

  defp mark(:page), do: "bg-chart-page forced-color-adjust-none"
  defp mark(:request), do: "bg-chart-page forced-color-adjust-none"
  defp mark(:app), do: "bg-chart-app forced-color-adjust-none"
  defp mark(:job), do: "bg-chart-job forced-color-adjust-none"
  defp mark(:background), do: "bg-chart-background forced-color-adjust-none"
  defp mark(:running), do: "bg-chart-running forced-color-adjust-none"
  defp mark(:decoding), do: "bg-chart-decoding forced-color-adjust-none"
  defp mark(:waiting), do: "bg-chart-waiting forced-color-adjust-none"
  defp mark(:other), do: "bg-chart-other forced-color-adjust-none"

  attr :id, :string, required: true
  attr :timeline, :map, required: true
  attr :class, :any, default: nil

  def timeline(assigns) do
    assigns =
      assign(assigns,
        kinds: @kinds,
        whole: Enum.sum_by(assigns.timeline.totals, &elem(&1, 1))
      )

    ~H"""
    <.card
      id={@id}
      title="Database time"
      said={"#{Figures.time(@whole)} · #{every(@timeline)}"}
      class={@class}
    >
      <div class="p-4">
        <ul class="flex flex-wrap gap-x-5 gap-y-1 text-body-sm text-on-surface-muted">
          <li :for={{kind, took} <- @timeline.totals} class="flex items-center gap-2">
            <.dot kind={kind} />{@kinds[kind]}
            <span class="tabular-nums text-on-surface-strong">{Figures.time(took)}</span>
          </li>
          <li class="flex items-center gap-2">
            <span
              aria-hidden="true"
              class="inline-block h-1.5 w-4 rounded-full bg-chart-other forced-color-adjust-none"
            >
            </span>
            Library scan
          </li>
        </ul>

        <div
          dir="ltr"
          aria-hidden="true"
          class="mt-4 grid grid-cols-[auto_minmax(0,1fr)] gap-x-2"
        >
          <.axis marks={@timeline.axis.marks} said={&Figures.tick/1} />
          <div class="relative h-36">
            <.gridlines marks={@timeline.axis.marks} />
            <div id={"#{@id}-bars"} class="absolute inset-0 flex gap-px sm:gap-0.5">
              <div
                :for={bar <- @timeline.bars}
                title={if bar.whole > 0 or bar.scan?, do: said(bar)}
                class="flex h-full min-w-0 grow basis-0 flex-col justify-end hover:bg-fill-subtle-strong"
              >
                <span
                  :if={bar.whole > 0}
                  class="flex min-h-0.5 flex-col-reverse gap-px overflow-hidden rounded-t-sm"
                  style={"height: #{Float.round(bar.whole / @timeline.axis.top * 100, 2)}%"}
                >
                  <span
                    :for={{kind, _name} <- @kinds}
                    :if={Map.get(bar.kinds, kind, 0) > 0}
                    class={["block min-h-0", mark(kind)]}
                    style={"flex: #{bar.kinds[kind]} 1 0%"}
                  >
                  </span>
                </span>
              </div>
            </div>
          </div>
          <span></span>
          <div class="relative mt-2 h-1.5">
            <span
              :for={scan <- @timeline.scans}
              class="absolute inset-y-0 min-w-1 rounded-full bg-chart-other forced-color-adjust-none"
              style={"inset-inline-start: #{scan.left}%; width: #{scan.width}%"}
            >
            </span>
          </div>
          <span></span>
          <div class="relative mt-1 h-5 text-caption tabular-nums text-on-surface-muted">
            <span
              :for={label <- @timeline.labels}
              :if={label.at <= 97}
              class="absolute -translate-x-1/2 whitespace-nowrap"
              style={"inset-inline-start: #{max(label.at, 3)}%"}
            >
              {label.said}
            </span>
          </div>
        </div>

        <details
          id={"#{@id}-figures"}
          phx-mounted={JS.ignore_attributes("open")}
          class="mt-2 text-body-sm"
        >
          <summary
            id={"#{@id}-figures-summary"}
            class="min-h-control-height flex cursor-pointer items-center text-on-surface-strong"
          >
            In figures
          </summary>
          <ol
            id={"#{@id}-figures-list"}
            tabindex="0"
            aria-labelledby={"#{@id}-figures-summary"}
            class="max-h-72 overflow-y-auto tabular-nums text-on-surface-muted"
          >
            <li :for={bar <- @timeline.bars} :if={bar.whole > 0 or bar.scan?} class="py-1">
              {said(bar)}
            </li>
          </ol>
        </details>
      </div>
    </.card>
    """
  end

  defp every(%{stride: stride, cut?: cut?}) do
    apart = "every #{stride_said(stride)}"
    if cut?, do: "last #{PluteusWeb.Performance.days_kept()} days, #{apart}", else: apart
  end

  defp stride_said(stride) when stride < 3_600, do: "#{div(stride, 60)} min"
  defp stride_said(stride), do: "#{div(stride, 3_600)} h"

  defp said(bar) do
    kinds =
      for {kind, name} <- @kinds, took = bar.kinds[kind], do: "#{name} #{Figures.time(took)}"

    scan = if bar.scan?, do: ["library scan"], else: []
    Enum.join([Figures.moment(bar.began) | kinds ++ scan], " · ")
  end

  attr :marks, :list, required: true
  attr :said, :any, required: true

  def axis(assigns) do
    ~H"""
    <div
      aria-hidden="true"
      class="flex flex-col-reverse justify-between text-end text-caption leading-none tabular-nums text-on-surface-muted"
    >
      <span :for={mark <- @marks} class="-my-1.5 whitespace-nowrap">{@said.(mark)}</span>
    </div>
    """
  end

  attr :marks, :list, required: true

  def gridlines(assigns) do
    ~H"""
    <div aria-hidden="true" class="absolute inset-0 flex flex-col justify-between">
      <span
        :for={_mark <- @marks}
        class="border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
      >
      </span>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :spread, :map, required: true

  def small_histogram(assigns) do
    assigns = assign(assigns, :bars, Reading.small_histogram(assigns.spread))

    ~H"""
    <span
      id={@id}
      dir="ltr"
      role="img"
      aria-label={span_said(@spread)}
      title={span_said(@spread)}
      class={[
        "flex h-7 w-32 items-end gap-0.5",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-strong"
      ]}
    >
      <span
        :for={bar <- @bars}
        class={[
          "block grow basis-0 rounded-t-sm",
          bar.runs > 0 && "min-h-0.5 bg-chart-other forced-color-adjust-none"
        ]}
        style={"height: #{bar.height}%"}
      >
      </span>
    </span>
    """
  end

  defp span_said(spread) do
    {least, most} = spread |> Map.keys() |> Enum.min_max()
    {from, _} = PluteusWeb.Performance.bounds(least)
    {_, until} = PluteusWeb.Performance.bounds(most)
    "#{Figures.tick(from)} to #{Figures.tick(until)}"
  end

  attr :id, :string, required: true
  attr :spread, :map, required: true
  attr :marked, :integer, required: true
  attr :mark, :string, required: true, doc: "what the marked time is"

  def histogram(assigns) do
    assigns = assign(assigns, :drawn, Reading.histogram(assigns.spread, assigns.marked))

    ~H"""
    <div dir="ltr" class="grid grid-cols-[auto_minmax(0,1fr)] gap-x-2 p-4 pt-10">
      <.axis marks={@drawn.axis.marks} said={&Figures.count/1} />
      <div class="relative h-32">
        <.gridlines marks={@drawn.axis.marks} />
        <ol id={@id} class="absolute inset-0 flex">
          <li
            :for={bar <- @drawn.bars}
            title={bar_said(bar)}
            class="flex h-full min-w-0 grow basis-0 items-end justify-center hover:bg-fill-subtle-strong"
          >
            <span class="sr-only">{bar_said(bar)}</span>
            <span
              :if={bar.runs > 0}
              aria-hidden="true"
              class="block min-h-0.5 w-1/2 max-w-[2rem] rounded-t-sm bg-chart-run forced-color-adjust-none"
              style={"height: #{Float.round(bar.runs / @drawn.axis.top * 100, 2)}%"}
            >
            </span>
          </li>
        </ol>
        <span
          class={[
            "pointer-events-none absolute -top-5 bottom-0 border-dashed border-on-surface-muted",
            "border-s-[length:var(--sys-border-width-component)]"
          ]}
          style={"inset-inline-start: #{@drawn.marked}%"}
        >
          <span class={[
            "absolute top-0 whitespace-nowrap px-2 text-caption leading-none text-on-surface-strong",
            if(@drawn.marked > 60, do: "end-0", else: "start-0")
          ]}>
            {@mark} {Figures.time(@marked)}
          </span>
        </span>
      </div>
      <span></span>
      <div
        aria-hidden="true"
        class="mt-1 flex text-caption tabular-nums text-on-surface-muted"
      >
        <span
          :for={{bar, index} <- Enum.with_index(@drawn.bars)}
          class="min-w-0 grow basis-0 text-center whitespace-nowrap"
        >
          <span class={length(@drawn.bars) > 6 && rem(index, 2) == 1 && "hidden"}>
            {Figures.tick(bar.middle)}
          </span>
        </span>
      </div>
    </div>
    """
  end

  defp bar_said(bar) do
    "#{Figures.tick(bar.from)} to #{Figures.tick(bar.until)} · #{Figures.counted(bar.runs, "run", "runs")}"
  end

  attr :parts, :list, required: true
  attr :class, :any, default: "h-1.5"

  def split(assigns) do
    ~H"""
    <span
      role="img"
      aria-label={split_said(@parts)}
      title={split_said(@parts)}
      class={["flex w-full gap-0.5 overflow-hidden rounded-sm", @class]}
    >
      <span
        :for={part <- @parts}
        :if={part.took > 0}
        class={["block h-full min-w-0.5", mark(part.part)]}
        style={"flex: #{part.took} 1 0%"}
      >
      </span>
    </span>
    """
  end

  defp split_said(parts) do
    Enum.map_join(parts, " · ", fn part ->
      "#{@parts[part.part]} #{Figures.share(part.took, part.of)}"
    end)
  end

  attr :id, :string, required: true

  def split_legend(assigns) do
    assigns = assign(assigns, :parts, @parts)

    ~H"""
    <div id={@id} class="flex flex-wrap gap-x-4 gap-y-1 text-body-sm text-on-surface-muted">
      <span>A typical run</span>
      <span :for={{part, name} <- @parts} class="flex items-center gap-2">
        <.dot kind={part} />{name}
      </span>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :parts, :list, required: true

  def split_list(assigns) do
    assigns = assign(assigns, :names, @parts)

    ~H"""
    <div id={@id} class="p-4">
      <.split parts={@parts} class="h-7" />
      <dl class="mt-4 grid grid-cols-[minmax(0,1fr)_auto_auto] gap-x-6 gap-y-2 text-body-sm">
        <div :for={part <- @parts} class="contents">
          <dt class="flex items-center gap-2 text-on-surface-muted">
            <.dot kind={part.part} />{@names[part.part]}
          </dt>
          <dd class="text-end tabular-nums text-on-surface-strong">{Figures.time(part.took)}</dd>
          <dd class="text-end tabular-nums text-on-surface-muted">
            {Figures.share(part.took, part.of)}
          </dd>
        </div>
      </dl>
    </div>
    """
  end

  attr :took, :integer, required: true
  attr :all, :integer, required: true

  def share(assigns) do
    ~H"""
    <span class="flex flex-col items-end gap-1">
      <span class="tabular-nums">{Figures.time(@took)}</span>
      <.share_bar took={@took} all={@all} />
    </span>
    """
  end

  attr :took, :integer, required: true
  attr :all, :integer, required: true

  def share_bar(assigns) do
    ~H"""
    <span
      role="img"
      aria-label={Figures.share(@took, @all)}
      title={Figures.share(@took, @all)}
      class="block h-1 w-full overflow-hidden rounded-full bg-fill-subtle-strong"
    >
      <span
        class="block h-full min-w-0.5 rounded-full bg-chart-other forced-color-adjust-none"
        style={Figures.width(@took, @all)}
      >
      </span>
    </span>
    """
  end

  attr :run, :map, required: true
  attr :places, :map, required: true

  def waterfall(assigns) do
    shown = Enum.sum_by(assigns.run.longest, & &1.took)

    assigns =
      assign(assigns,
        ticks: Reading.ticks(max(assigns.run.took, 1)),
        rest: assigns.run.queries - length(assigns.run.longest),
        rest_took: max(assigns.run.database - shown, 0)
      )

    ~H"""
    <div class="px-4 py-3 text-body-sm">
      <div
        :if={@run.longest != []}
        aria-hidden="true"
        class={[
          "grid grid-cols-[minmax(0,2fr)_minmax(0,3fr)_4.5rem] items-end gap-x-3 pb-2",
          "sm:grid-cols-[16rem_minmax(0,1fr)_5rem]"
        ]}
      >
        <span></span>
        <span
          dir="ltr"
          class="relative block h-4 text-caption tabular-nums text-on-surface-muted"
        >
          <span
            :for={tick <- @ticks}
            :if={tick.at <= 92}
            class="absolute whitespace-nowrap"
            style={"inset-inline-start: #{tick.at}%"}
          >
            {Figures.tick(tick.took)}
          </span>
        </span>
        <span></span>
      </div>
      <ol id="performance-slowest-queries">
        <li
          :for={{query, index} <- Enum.with_index(@run.longest)}
          id={"performance-slowest-#{index}"}
          class={[
            "grid grid-cols-[minmax(0,2fr)_minmax(0,3fr)_4.5rem] items-center gap-x-3",
            "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle",
            "sm:grid-cols-[16rem_minmax(0,1fr)_5rem]"
          ]}
        >
          <span class="flex min-w-0 flex-wrap items-center gap-x-2">
            <.placed
              id={"performance-slowest-#{index}-query"}
              statement={query.statement}
              place={@places[query.statement]}
            />
            <span :if={query.repeat?} class={Standing.wash(:warning)}>Repeat</span>
          </span>
          <span dir="ltr" class="relative block h-3" title={"After #{Figures.time(query.offset)}"}>
            <span class="sr-only">After {Figures.time(query.offset)}</span>
            <span
              class={[
                "absolute inset-y-0 min-w-0.5 rounded-sm",
                if(query.repeat?,
                  do: "bg-chart-repeat forced-color-adjust-none",
                  else: "bg-chart-run forced-color-adjust-none"
                )
              ]}
              style={"inset-inline-start: #{along(query.offset, @run.took)}%; #{Figures.width(query.took, max(@run.took, 1))}"}
            >
            </span>
          </span>
          <span class="text-end tabular-nums text-on-surface-strong">{Figures.time(query.took)}</span>
        </li>
      </ol>
      <p
        :if={@rest > 0}
        id="performance-slowest-rest"
        class={[
          "pt-3 text-on-surface-muted",
          "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
        ]}
      >
        {Figures.counted(@rest, "more query", "more queries")} · {Figures.time(@rest_took)}
      </p>
      <p :if={@run.queries == 0} id="performance-slowest-none" class="text-on-surface-muted">
        No queries
      </p>
    </div>
    """
  end

  defp along(offset, took), do: Float.round(min(offset / max(took, 1), 1.0) * 100, 2)

  attr :id, :string, required: true
  attr :statement, :string, required: true
  attr :place, :map, required: true

  defp placed(%{place: nil} = assigns) do
    ~H"""
    <span id={@id} class="inline-flex min-h-control-height items-center text-on-surface-muted">
      Not recorded
    </span>
    """
  end

  defp placed(assigns) do
    ~H"""
    <.link
      id={@id}
      patch={~p"/settings/performance/query/#{@statement}"}
      class="inline-flex min-h-control-height min-w-0 flex-wrap items-center gap-x-2 text-on-surface-strong hover:underline"
    >
      <span class="break-all">{Figures.short_place(@place.at)}</span> <.which which={@place.which} />
    </.link>
    """
  end

  attr :which, :any, required: true, doc: "which of its line's queries it is, or nil where alone"

  def which(assigns) do
    ~H"""
    <span :if={@which} class="whitespace-nowrap text-caption text-on-surface-muted">
      {elem(@which, 0)} of {elem(@which, 1)}
    </span>
    """
  end

  attr :id, :string, required: true
  attr :shown, :integer, required: true
  attr :of, :integer, required: true
  attr :more, :string, required: true, doc: "where the list shows more"
  attr :class, :any, default: "xl:px-4"

  def shown(assigns) do
    ~H"""
    <div class={[
      "flex flex-wrap items-center justify-between gap-3 py-2 text-body-sm text-on-surface-muted",
      "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle",
      @class
    ]}>
      <span id={"#{@id}-shown"} class="tabular-nums">
        {Figures.count(@shown)} of {Figures.count(@of)}
      </span>
      <.button :if={@shown < @of} id={"#{@id}-more"} patch={@more}>Show more</.button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :by, :atom, required: true
  attr :options, :list, required: true

  def order(assigns) do
    ~H"""
    <form id={@id} phx-change="order" class="flex items-center justify-between gap-4 py-2">
      <label for={"#{@id}-by"} class="text-body-sm text-on-surface-muted">Order</label>
      <select
        id={"#{@id}-by"}
        name="by"
        class={[
          "min-h-control-height rounded-md bg-fill-subtle px-3 text-body-md text-on-surface-strong",
          "border-[length:var(--sys-border-width-component)] border-border-strong"
        ]}
      >
        {Phoenix.HTML.Form.options_for_select(@options, @by)}
      </select>
    </form>
    """
  end
end
