defmodule PluteusWeb.Findings.Overview do
  @moduledoc "The findings page: what is open by group and by kind, what waits for a decision, what is set aside and what is cleared."

  use PluteusWeb, :html

  import PluteusWeb.Findings.Parts
  import PluteusWeb.Performance.Charts, only: [card: 1, ground: 0, heading: 1]

  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Clock
  alias PluteusWeb.Findings.Checks
  alias PluteusWeb.Findings.Groups
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Standing
  alias PluteusWeb.Words

  @tabs [
    index: {"open", "Open", :open},
    set_aside: {"set-aside", "Set aside", :set_aside},
    cleared: {"cleared", "Cleared", :cleared}
  ]

  @unfolded 2
  @sides_named 3

  @doc "Where one of the page's lists is, narrowed to what is sought in it."
  @spec address(:index | :set_aside | :cleared, String.t()) :: String.t()
  def address(list, find \\ "")
  def address(:index, ""), do: ~p"/findings"
  def address(:index, find), do: ~p"/findings?#{[find: find]}"
  def address(:set_aside, ""), do: ~p"/findings/set-aside"
  def address(:set_aside, find), do: ~p"/findings/set-aside?#{[find: find]}"
  def address(:cleared, ""), do: ~p"/findings/cleared"
  def address(:cleared, find), do: ~p"/findings/cleared?#{[find: find]}"

  attr :list, :atom, required: true
  attr :counts, :map, required: true
  attr :waiting, :map, required: true, doc: "from `Pluteus.Dedup.Sets`"
  attr :checks, :map, required: true
  attr :find, :string, required: true

  def header(assigns) do
    assigns =
      assign(assigns, tabs: @tabs, to_decide: assigns.waiting.sets + assigns.waiting.pairs)

    ~H"""
    <.heading id="findings" title="Findings">
      <:facts>
        <Checks.facts checks={@checks} />
        <span
          id="findings-to-decide"
          class={if @to_decide > 0, do: [Standing.wash(:warning), "tabular-nums"]}
        >
          {if @to_decide > 0, do: "#{Figures.count(@to_decide)} to decide", else: "Nothing to decide"}
        </span>
        <span id="findings-open" class="tabular-nums">
          {if @counts.open > 0, do: "#{Figures.count(@counts.open)} open", else: "Nothing open"}
        </span>
        <Checks.checked checks={@checks} />
      </:facts>
    </.heading>

    <div class="flex flex-wrap items-center justify-between gap-3">
      <nav
        aria-label="Findings by state"
        class="flex max-w-full flex-wrap gap-1 rounded-md bg-surface-base p-1 max-sm:w-full"
      >
        <.link
          :for={{list, {slug, said, state}} <- @tabs}
          id={"findings-tab-#{slug}"}
          patch={address(list)}
          aria-current={if list == @list, do: "page"}
          class={[
            "group inline-flex min-h-control-height items-center justify-center gap-2 rounded-sm px-3 text-body-sm max-sm:grow",
            "border-[length:var(--sys-border-width-component)] border-transparent text-on-surface-muted",
            "hover:text-on-surface-strong aria-[current=page]:border-border-strong",
            "aria-[current=page]:bg-surface-raised aria-[current=page]:text-on-surface-strong"
          ]}
        >
          <.icon
            name="hero-check-circle-micro"
            class="hidden shrink-0 group-aria-[current=page]:block"
          />
          {said}
          <span class="tabular-nums text-on-surface-muted">{Figures.count(@counts[state])}</span>
        </.link>
      </nav>
      <form
        id="findings-find"
        role="search"
        phx-change="find"
        phx-submit="find"
        class="relative max-sm:w-full sm:w-72"
      >
        <.icon
          name="hero-magnifying-glass-mini"
          class="pointer-events-none absolute start-3 top-1/2 -translate-y-1/2 text-on-surface-muted"
        />
        <input
          id="findings-find-field"
          type="search"
          name="find"
          value={@find}
          phx-debounce="300"
          autocomplete="off"
          aria-label="Title, file or folder"
          placeholder="Title, file or folder"
          class={[
            "min-h-control-height w-full rounded-md bg-fill-subtle ps-10 pe-3 text-body-md",
            "text-on-surface-strong placeholder:text-on-surface-muted",
            "border-[length:var(--sys-border-width-component)] border-border-strong"
          ]}
        />
      </form>
    </div>
    """
  end

  attr :largest, :list, required: true
  attr :open, :integer, required: true

  def largest(assigns) do
    assigns = assign(assigns, :held, Enum.sum_by(assigns.largest, & &1.count))

    ~H"""
    <.card
      id="findings-largest"
      title="Largest groups"
      said={"#{Figures.count(@held)} of #{Figures.count(@open)}"}
    >
      <.columns class={group_columns()}>
        <span>Group</span>
        <span></span>
        <span class="text-end">Open</span>
        <span></span>
      </.columns>
      <ul>
        <li
          :for={group <- @largest}
          id={group_id(group)}
          class={[linked_row(), group_columns()]}
        >
          <span class="flex min-w-0 flex-col">
            <.link
              id={"#{group_id(group)}-link"}
              navigate={Groups.address(group)}
              class="text-on-surface-strong after:absolute after:inset-0 hover:underline"
            >
              <bdi class="wrap-anywhere">{Groups.name(group)}</bdi>
            </.link>
            <span class="text-caption wrap-anywhere text-on-surface-muted">
              {Groups.about(group)}
            </span>
          </span>
          <.part part={group.count} whole={@open} />
          <span class="text-end tabular-nums text-on-surface-strong">
            {Figures.count(group.count)}<span class="sr-only"> open</span>
          </span>
          <.icon name="hero-chevron-right-micro" class="text-on-surface-muted md:hidden" />
          <span class="relative z-1 text-end max-md:hidden"><.offered group={group} /></span>
        </li>
      </ul>
    </.card>
    """
  end

  defp group_id(group), do: "findings-group-#{group.kind}-#{group.key}"

  defp group_columns,
    do: [
      "grid-cols-[minmax(0,1fr)_auto_auto]",
      "md:grid-cols-[minmax(0,1fr)_8rem_4.5rem_10.5rem] lg:grid-cols-[minmax(0,1fr)_16rem_5rem_11rem]"
    ]

  attr :group, :map, required: true

  defp offered(assigns) do
    assigns = assign(assigns, offered: Groups.offered(assigns.group), id: group_id(assigns.group))

    ~H"""
    <%= case @offered do %>
      <% {:open, said, at} -> %>
        <.button id={"#{@id}-open"} navigate={at} aria-describedby={"#{@id}-link"}>
          {said}
        </.button>
      <% {:act, act, said} -> %>
        <.button
          type="button"
          id={"#{@id}-act"}
          phx-click="act"
          phx-value-act={act}
          phx-value-kind={@group.kind}
          phx-value-group={@group.key}
          aria-describedby={"#{@id}-link"}
        >
          {said}
        </.button>
    <% end %>
    """
  end

  attr :places, :list, required: true
  attr :waiting, :map, required: true
  attr :first_pair, :string, required: true

  def to_decide(assigns) do
    ~H"""
    <.card id="findings-decide" title="To decide" said={waiting_said(@waiting)}>
      <.columns :if={@places != []} class={place_columns()}>
        <span>Title</span>
        <span class="text-end">Files</span>
        <span class="text-end">Copies</span>
        <span class="text-end">Repeated</span>
        <span></span>
      </.columns>
      <ul>
        <li
          :for={place <- @places}
          id={"findings-place-#{place.key}"}
          class={[linked_row(), place_columns()]}
        >
          <span class="flex min-w-0 flex-col items-start">
            <span class="flex min-w-0 flex-wrap items-center gap-x-2">
              <.link
                id={"findings-place-#{place.key}-link"}
                navigate={~p"/findings/copies/#{place.key}"}
                class="text-on-surface-strong after:absolute after:inset-0 hover:underline"
              >
                <bdi class="wrap-anywhere">{place.name}</bdi>
              </.link>
              <span :if={place.different > 0} class={Standing.wash(:warning)}>
                Different {members(place)}
              </span>
            </span>
            <span class="text-caption wrap-anywhere text-on-surface-muted">
              {sides_said(place)}<span class="md:hidden">{dotted(sides_said(place))}{Words.size(
                place.bytes
              )} repeated</span>
            </span>
          </span>
          <span class="text-end tabular-nums text-on-surface-strong">
            {Figures.count(place.sets)}<span class="sr-only">{files(place.sets)}</span>
          </span>
          <span class="text-end tabular-nums text-on-surface-strong max-md:hidden">
            {Figures.count(place.copies)}<span class="sr-only"> copies</span>
          </span>
          <span class="text-end tabular-nums text-on-surface-strong max-md:hidden">
            {Words.size(place.bytes)}<span class="sr-only"> repeated</span>
          </span>
          <.icon name="hero-chevron-right-micro" class="text-on-surface-muted" />
        </li>
      </ul>
      <.more
        :if={@places != []}
        id="findings-places"
        shown={length(@places)}
        of={@waiting.places}
        said={" #{places(@waiting.places)} · #{Words.size(@waiting.bytes)} repeated"}
        event="more-places"
      >
        <.pairs waiting={@waiting} first_pair={@first_pair} />
      </.more>
      <div :if={@places == []} class="px-4 py-3">
        <.pairs waiting={@waiting} first_pair={@first_pair} />
      </div>
    </.card>
    """
  end

  attr :waiting, :map, required: true
  attr :first_pair, :string, required: true

  defp pairs(assigns) do
    ~H"""
    <.button :if={@first_pair} id="findings-pairs" navigate={~p"/findings/pairs/#{@first_pair}"}>
      {Figures.counted(@waiting.pairs, "pair", "pairs")}
    </.button>
    """
  end

  defp place_columns,
    do:
      "grid-cols-[minmax(0,1fr)_auto_auto] md:grid-cols-[minmax(0,1fr)_5rem_5rem_6.5rem_1.25rem]"

  defp waiting_said(%{sets: 0, pairs: pairs}), do: Figures.counted(pairs, "pair", "pairs")

  defp waiting_said(%{sets: sets, pairs: pairs}) do
    held = "#{Figures.counted(sets, "file", "files")} held more than once"
    if pairs == 0, do: held, else: "#{held} · #{Figures.counted(pairs, "pair", "pairs")}"
  end

  defp files(1), do: " file"
  defp files(_several), do: " files"

  defp places(1), do: "place"
  defp places(_several), do: "places"

  defp dotted(""), do: ""
  defp dotted(_said), do: " · "

  defp members(%{sides: sides}) do
    with [category] when is_binary(category) <- sides |> Enum.map(& &1.category) |> Enum.uniq(),
         true <- category in Surfaces.drawn_categories(),
         %{members: members} when is_binary(members) <- Surfaces.category_icon(category) do
      members
    else
      _of_no_one_kind -> "files"
    end
  end

  defp sides_said(%{name: name, sides: sides} = place) do
    named = sides |> Enum.map(&side(&1, name)) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    [sides_named(named), if(!match?([_, _ | _], named), do: sided(place))]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp sides_named([]), do: nil

  defp sides_named(named) when length(named) > @sides_named,
    do:
      Enum.join(Enum.take(named, @sides_named), ", ") <>
        " and #{length(named) - @sides_named} more"

  defp sides_named(named), do: Words.listed(named)

  defp side(%{season: season, name: name}, name) when is_integer(season), do: "Season #{season}"
  defp side(%{name: name}, name), do: nil

  defp side(%{season: season, name: other}, _name) when is_integer(season),
    do: "#{Words.isolated(other)} season #{season}"

  defp side(%{name: other}, _name), do: Words.isolated(other)

  defp sided(%{sides: [%{kind: :folder} | _others] = sides}), do: "#{length(sides)} folders"
  defp sided(%{sides: [%{kind: :copy} | _others], sets: 1}), do: nil
  defp sided(%{sides: [%{kind: :copy} | _others] = sides}), do: "#{length(sides)} copies each"
  defp sided(_wholes), do: nil

  attr :sections, :list, required: true
  attr :joined, :list, required: true, doc: "the groups of what was joined automatically"

  def sections(assigns) do
    assigns =
      assign(assigns,
        columns: assigns.sections |> Enum.map(&with_rows(&1, assigns.joined)) |> in_two(),
        folds: assigns.sections |> Enum.map(&with_rows(&1, assigns.joined)) |> Enum.with_index()
      )

    ~H"""
    <div class="flex flex-col gap-4 md:hidden">
      <details
        :for={{section, index} <- @folds}
        id={"findings-#{section.name}-fold"}
        open={index < unfolded()}
        phx-mounted={JS.ignore_attributes("open")}
        class={[ground(), "group"]}
      >
        <summary
          id={"findings-#{section.name}-fold-summary"}
          class="flex min-h-control-height cursor-pointer list-none items-center gap-3 px-4 text-body-sm [&::-webkit-details-marker]:hidden"
        >
          <h2 class="grow text-body-md font-semibold text-on-surface-strong">{section.title}</h2>
          <span class="tabular-nums text-on-surface-strong">{Figures.count(section.count)}</span>
          <.icon
            name="hero-chevron-down-mini"
            class="shrink-0 text-on-surface-muted group-open:rotate-180"
          />
        </summary>
        <.rows section={section} narrow />
        <div :if={all(section.name)} class={[ruled(), "px-4 py-3"]}>
          <.act_on_all section={section} narrow />
        </div>
      </details>
    </div>
    <div class="grid items-start gap-6 max-md:hidden xl:grid-cols-2">
      <div :for={column <- @columns} :if={column != []} class="flex min-w-0 flex-col gap-6">
        <.card
          :for={section <- column}
          id={"findings-#{section.name}"}
          title={section.title}
          said={Figures.count(section.count)}
        >
          <:actions :if={all(section.name)}><.act_on_all section={section} /></:actions>
          <.columns class={kind_columns()}>
            <span>Kind</span>
            <span>{if section.name != "joined_as_one", do: "Largest group"}</span>
            <span class="text-end">Open</span>
          </.columns>
          <.rows section={section} />
        </.card>
      </div>
    </div>
    """
  end

  defp unfolded, do: @unfolded

  defp with_rows(%{name: "joined_as_one"} = section, joined) do
    rows =
      for group <- joined do
        %{
          key: "#{group.kind}-#{group.key}",
          said: Groups.name(group),
          at: Groups.address(group),
          largest: nil,
          count: group.count
        }
      end

    Map.put(section, :rows, rows)
  end

  defp with_rows(section, _joined) do
    rows =
      for kind <- section.kinds do
        %{
          key: kind.kind,
          said: kind.title,
          at: Groups.kind_address(kind.kind),
          largest: kind.largest,
          count: kind.count
        }
      end

    Map.put(section, :rows, rows)
  end

  defp in_two(sections) do
    {first, second, _lengths} =
      Enum.reduce(sections, {[], [], {0, 0}}, fn section, {first, second, {one, two}} ->
        rows = length(section.rows) + 2

        if one <= two,
          do: {first ++ [section], second, {one + rows, two}},
          else: {first, second ++ [section], {one, two + rows}}
      end)

    [first, second]
  end

  attr :section, :map, required: true
  attr :narrow, :boolean, default: false

  defp rows(assigns) do
    ~H"""
    <ul class={@narrow && ruled()}>
      <li
        :for={row <- @section.rows}
        id={"findings-kind-#{row.key}#{suffix(@narrow)}"}
        class={[linked_row(), kind_columns()]}
      >
        <.link
          id={"findings-kind-#{row.key}-link#{suffix(@narrow)}"}
          navigate={row.at}
          class="text-on-surface-strong after:absolute after:inset-0 hover:underline"
        >
          <bdi class="wrap-anywhere">{row.said}</bdi>
        </.link>
        <span class="flex min-w-0 gap-1 text-on-surface-muted max-md:hidden">
          <bdi :if={row.largest} class="truncate" title={Groups.name(row.largest)}>
            {Groups.name(row.largest)}
          </bdi>
          <span :if={row.largest} class="shrink-0 tabular-nums">
            · {Figures.count(row.largest.count)}
          </span>
        </span>
        <span class="text-end tabular-nums text-on-surface-strong">
          {Figures.count(row.count)}<span class="sr-only"> open</span>
        </span>
        <.icon name="hero-chevron-right-micro" class="text-on-surface-muted md:hidden" />
      </li>
    </ul>
    """
  end

  defp kind_columns,
    do: "grid-cols-[minmax(0,1fr)_auto_auto] md:grid-cols-[minmax(0,2fr)_minmax(0,2fr)_4.5rem]"

  defp suffix(true), do: "-narrow"
  defp suffix(false), do: nil

  attr :section, :map, required: true
  attr :narrow, :boolean, default: false

  defp act_on_all(assigns) do
    assigns = assign(assigns, :all, all(assigns.section.name))

    ~H"""
    <.button
      type="button"
      id={"findings-#{@section.name}-all#{suffix(@narrow)}"}
      phx-click="act-on-section"
      phx-value-section={@section.name}
    >
      {elem(@all, 1)}
    </.button>
    """
  end

  @doc "The action a section's findings are offered with all at once, or nil where there is none."
  @spec all(String.t()) :: {:seen | :try_again, String.t()} | nil
  def all("joined_as_one"), do: {:seen, "Mark all seen"}
  def all("not_made"), do: {:try_again, "Try all again"}
  def all(_section), do: nil

  attr :groups, :list, required: true
  attr :shown, :integer, required: true
  attr :count, :integer, required: true
  attr :by, :map, required: true, doc: "the name of each person who set a group aside"
  attr :now, DateTime, required: true

  def set_aside(assigns) do
    ~H"""
    <.card id="findings-set-aside" title="Set aside" said={Figures.count(@count)}>
      <p :if={@groups == []} id="findings-none" class="px-4 py-3 text-body-sm text-on-surface-muted">
        None
      </p>
      <.columns :if={@groups != []} class={aside_columns()}>
        <span>Group</span>
        <span>By</span>
        <span>When</span>
        <span class="text-end">Findings</span>
        <span></span>
      </.columns>
      <ul>
        <li
          :for={group <- Enum.take(@groups, @shown)}
          id={aside_id(group)}
          class={[row(), aside_columns()]}
        >
          <span class="flex min-w-0 flex-col">
            <bdi id={"#{aside_id(group)}-name"} class="wrap-anywhere text-on-surface-strong">
              {Groups.name(group)}
            </bdi>
            <span class="text-caption wrap-anywhere text-on-surface-muted">
              {Groups.about(group)}<span class="md:hidden"> · By {by(@by, group)} · When {Clock.at(
                group.set_aside_at,
                @now
              )}</span>
            </span>
          </span>
          <span class="wrap-anywhere text-on-surface-muted max-md:hidden">
            <span class="sr-only">By </span>{by(@by, group)}
          </span>
          <span class="tabular-nums text-on-surface-muted max-md:hidden">
            <span class="sr-only">When </span>{Clock.at(group.set_aside_at, @now)}
          </span>
          <span class="text-end tabular-nums text-on-surface-strong">
            {Figures.count(group.count)}<span class="sr-only"> set aside</span>
          </span>
          <span class="text-end">
            <.button
              type="button"
              id={"#{aside_id(group)}-reopen"}
              phx-click="reopen"
              phx-value-kind={group.kind}
              phx-value-group={group.key}
              phx-value-at={DateTime.to_iso8601(group.set_aside_at)}
              aria-describedby={"#{aside_id(group)}-name"}
            >
              Reopen
            </.button>
          </span>
        </li>
      </ul>
      <.more
        id="findings-set-aside-groups"
        shown={min(@shown, length(@groups))}
        of={length(@groups)}
        event="more-set-aside"
      />
    </.card>
    """
  end

  defp aside_id(group) do
    at = DateTime.to_unix(group.set_aside_at, :microsecond)
    "set-aside-#{group.kind}-#{group.key}-#{at}"
  end

  defp aside_columns,
    do:
      "grid-cols-[minmax(0,1fr)_auto_auto] md:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_7rem_5rem_7rem]"

  defp by(named, %{set_aside_by: principal}), do: Map.fetch!(named, principal) || "No person"

  attr :listed, :map, required: true
  attr :count, :integer, required: true
  attr :by, :map, required: true
  attr :now, DateTime, required: true

  def cleared(assigns) do
    ~H"""
    <.card id="findings-cleared" title="Cleared" said={Figures.count(@count)}>
      <p
        :if={@listed.rows == []}
        id="findings-none"
        class="px-4 py-3 text-body-sm text-on-surface-muted"
      >
        None
      </p>
      <.columns :if={@listed.rows != []} class={cleared_columns()}>
        <span>File</span>
        <span>Kind</span>
        <span>By</span>
        <span class="text-end">When</span>
      </.columns>
      <ul>
        <li
          :for={row <- @listed.rows}
          id={"finding-#{row.finding.id}"}
          class={[linked_row(), cleared_columns()]}
        >
          <.found row={row} listed={@listed} />
          <span class="text-on-surface-muted">
            <span class="md:sr-only">Kind </span>{Groups.title(row.finding.kind)}
          </span>
          <span class="wrap-anywhere text-on-surface-muted">
            <span class="md:sr-only">By </span>{Map.fetch!(@by, row.finding.cleared_by) ||
              "No person"}
          </span>
          <span class="tabular-nums text-on-surface-muted md:text-end">
            <span class="md:sr-only">When </span>{Clock.at(row.finding.cleared_at, @now)}
          </span>
        </li>
      </ul>
      <.more
        id="findings-cleared-list"
        shown={length(@listed.rows)}
        of={@count}
        event="more-listed"
      />
    </.card>
    """
  end

  defp cleared_columns,
    do: "md:grid-cols-[minmax(0,2fr)_minmax(0,1fr)_minmax(0,1fr)_7.5rem]"

  attr :listed, :map, required: true
  attr :find, :string, required: true

  def results(assigns) do
    ~H"""
    <.card
      id="findings-results"
      title={@find}
      said={Figures.counted(@listed.count, "finding", "findings")}
    >
      <p
        :if={@listed.rows == []}
        id="findings-none"
        class="px-4 py-3 text-body-sm text-on-surface-muted"
      >
        None
      </p>
      <.columns :if={@listed.rows != []} class={result_columns()}>
        <span>File</span>
        <span>Kind</span>
      </.columns>
      <ul>
        <li
          :for={row <- @listed.rows}
          id={"finding-#{row.finding.id}"}
          class={[linked_row(), result_columns()]}
        >
          <.found row={row} listed={@listed} />
          <span class="text-on-surface-muted">
            <span class="md:sr-only">Kind </span>{Groups.title(row.finding.kind)}
          </span>
        </li>
      </ul>
      <.more
        id="findings-results-list"
        shown={length(@listed.rows)}
        of={@listed.count}
        event="more-listed"
      />
    </.card>
    """
  end

  defp result_columns, do: "md:grid-cols-[minmax(0,2fr)_minmax(0,1fr)]"

  attr :row, :map, required: true
  attr :listed, :map, required: true

  defp found(assigns) do
    ~H"""
    <.file
      id={"finding-#{@row.finding.id}-link"}
      row={@row}
      affected={Map.fetch!(@listed.affected, @row.finding.id)}
      holdings={@listed.holdings}
      at={~p"/findings/kinds/#{@row.finding.kind}?#{[finding: @row.finding.id]}"}
    />
    """
  end
end
