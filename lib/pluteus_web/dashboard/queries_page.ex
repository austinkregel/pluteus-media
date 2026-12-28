defmodule PluteusWeb.Dashboard.QueriesPage do
  @moduledoc "What each distinct query costs, the line that runs it, and the pages that ask for one of them."

  use Phoenix.LiveDashboard.PageBuilder, refresher?: true

  import PluteusWeb.Dashboard.Figures
  import PluteusWeb.Dashboard.Recording, only: [recording: 1]

  alias PluteusWeb.Dashboard.Recording
  alias PluteusWeb.Performance

  @impl true
  def menu_link(_session, _capabilities), do: {:ok, "Queries"}

  @impl true
  def mount(_params, _session, socket), do: {:ok, Recording.read(socket)}

  @impl true
  def handle_params(params, _uri, socket) do
    id = params["statement"]
    statement = id && Performance.statement_of(id)

    {:noreply, assign(socket, statement: statement, unrecorded?: id != nil and statement == nil)}
  end

  @impl true
  def handle_refresh(socket), do: {:noreply, Recording.read(socket)}

  @impl true
  def handle_event("reset", _params, socket), do: {:noreply, Recording.reset(socket)}

  def handle_event("open", %{"statement" => id}, socket),
    do:
      {:noreply,
       push_patch(socket, to: live_dashboard_path(socket, socket.assigns.page, statement: id))}

  def handle_event("work", %{"work" => work}, socket) do
    page = %{socket.assigns.page | route: :pages, params: %{}}
    {:noreply, push_navigate(socket, to: live_dashboard_path(socket, page, work: work))}
  end

  @impl true
  def render(%{statement: nil} = assigns) do
    ~H"""
    <.recording about={@about} unrecorded?={@unrecorded?} />
    <.live_table
      id="performance-queries"
      dom_id="performance-queries"
      page={@page}
      title="Queries"
      row_fetcher={&statements/2}
      row_attrs={&[{"phx-click", "open"}, {"phx-value-statement", &1.id}]}
      default_sort_by={:total}
      rows_name="queries"
    >
      <:col :let={query} field={:sql} header="Query">{String.slice(query.sql, 0, 160)}</:col>
      <:col field={:at} header="From" sortable={:asc} />
      <:col :let={query} field={:runs} text_align="right" sortable={:desc}>{count(query.runs)}</:col>
      <:col :let={query} field={:failed} text_align="right" sortable={:desc}>
        {count(query.failed)}
      </:col>
      <:col :let={query} field={:total} text_align="right" sortable={:desc}>{time(query.total)}</:col>
      <:col :let={query} field={:slowest} text_align="right" sortable={:desc}>
        {time(query.slowest)}
      </:col>
      <:col :let={query} field={:most_rows} header="Most rows" text_align="right" sortable={:desc}>
        {count(query.most_rows)}
      </:col>
    </.live_table>
    """
  end

  def render(assigns) do
    ~H"""
    <.recording about={@about} />
    <p>
      <.link patch={live_dashboard_path(@socket, %{@page | params: %{}})}>Queries</.link>
    </p>
    <div id="performance-statement" class="card mb-4">
      <div class="card-body">
        <h6 :if={@statement.at} class="card-title">{@statement.at}</h6>
        <pre class="mb-0" style="white-space: pre-wrap">{@statement.sql}</pre>
      </div>
    </div>
    <.live_table
      id="performance-query-pages"
      dom_id="performance-query-pages"
      page={@page}
      title="Asked for by"
      row_fetcher={&asking(&1, &2, @statement.id)}
      row_attrs={&[{"phx-click", "work"}, {"phx-value-work", to_param(&1.key)}]}
      default_sort_by={:total}
      rows_name="entries"
    >
      <:col field={:kind} sortable={:asc} />
      <:col field={:name} sortable={:asc} />
      <:col :let={asked} field={:runs} text_align="right" sortable={:desc}>{count(asked.runs)}</:col>
      <:col :let={asked} field={:repeated} text_align="right" sortable={:desc}>
        {count(asked.repeated)}
      </:col>
      <:col :let={asked} field={:total} text_align="right" sortable={:desc}>{time(asked.total)}</:col>
      <:col :let={asked} field={:slowest} text_align="right" sortable={:desc}>
        {time(asked.slowest)}
      </:col>
      <:col :let={asked} field={:rows} text_align="right" sortable={:desc}>{count(asked.rows)}</:col>
    </.live_table>
    """
  end

  defp statements(params, _node),
    do: chosen(Performance.statements(), params, &"#{&1.sql} #{&1.at}")

  defp asking(params, _node, statement) do
    statement
    |> Performance.asking()
    |> Enum.map(&Map.merge(&1, %{kind: kind(&1.key), name: elem(&1.key, 1)}))
    |> chosen(params, &"#{&1.kind} #{&1.name}")
  end
end
