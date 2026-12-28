defmodule PluteusWeb.Dashboard.PagesPage do
  @moduledoc "What each page, action, request and job costs, and the queries behind one of them."

  use Phoenix.LiveDashboard.PageBuilder, refresher?: true

  import PluteusWeb.Dashboard.Figures
  import PluteusWeb.Dashboard.Recording, only: [recording: 1]

  alias PluteusWeb.Dashboard.Recording
  alias PluteusWeb.Performance

  @impl true
  def menu_link(_session, _capabilities), do: {:ok, "Pages"}

  @impl true
  def mount(_params, _session, socket), do: {:ok, Recording.read(socket)}

  @impl true
  def handle_params(params, _uri, socket) do
    work = params["work"]
    key = work && recorded(work)

    {:noreply, assign(socket, key: key, unrecorded?: work != nil and key == nil)}
  end

  defp recorded(work),
    do: Enum.find_value(Performance.works(), &if(to_param(&1.key) == work, do: &1.key))

  @impl true
  def handle_refresh(socket), do: {:noreply, Recording.read(socket)}

  @impl true
  def handle_event("reset", _params, socket), do: {:noreply, Recording.reset(socket)}

  def handle_event("open", %{"work" => work}, socket),
    do:
      {:noreply,
       push_patch(socket, to: live_dashboard_path(socket, socket.assigns.page, work: work))}

  def handle_event("query", %{"statement" => id}, socket) do
    page = %{socket.assigns.page | route: :queries, params: %{}}
    {:noreply, push_navigate(socket, to: live_dashboard_path(socket, page, statement: id))}
  end

  @impl true
  def render(%{key: nil} = assigns) do
    ~H"""
    <.recording about={@about} unrecorded?={@unrecorded?} />
    <.live_table
      id="performance-pages"
      dom_id="performance-pages"
      page={@page}
      title="Pages"
      row_fetcher={&works/2}
      row_attrs={&[{"phx-click", "open"}, {"phx-value-work", to_param(&1.key)}]}
      default_sort_by={:database}
      rows_name="entries"
    >
      <:col field={:kind} sortable={:asc} />
      <:col field={:name} sortable={:asc} />
      <:col :let={work} field={:runs} text_align="right" sortable={:desc}>{count(work.runs)}</:col>
      <:col :let={work} field={:failed} text_align="right" sortable={:desc}>
        {count(work.failed)}
      </:col>
      <:col :let={work} field={:typical} text_align="right" sortable={:desc}>
        {time(work.typical)}
      </:col>
      <:col :let={work} field={:slowest} text_align="right" sortable={:desc}>
        {time(work.slowest)}
      </:col>
      <:col :let={work} field={:queries} text_align="right" sortable={:desc}>
        {count(work.queries)}
      </:col>
      <:col :let={work} field={:repeated} text_align="right" sortable={:desc}>
        {count(work.repeated)}
      </:col>
      <:col :let={work} field={:database} header="Database time" text_align="right" sortable={:desc}>
        {time(work.database)}
      </:col>
      <:col :let={work} field={:rows} text_align="right" sortable={:desc}>{count(work.rows)}</:col>
    </.live_table>
    """
  end

  def render(assigns) do
    ~H"""
    <.recording about={@about} />
    <p id="performance-work">
      <.link patch={live_dashboard_path(@socket, %{@page | params: %{}})}>Pages</.link>
    </p>
    <.live_table
      id="performance-page-queries"
      dom_id="performance-page-queries"
      page={@page}
      title={"#{kind(@key)} · #{elem(@key, 1)}"}
      row_fetcher={&queries(&1, &2, @key)}
      row_attrs={&[{"phx-click", "query"}, {"phx-value-statement", &1.statement}]}
      default_sort_by={:total}
      rows_name="queries"
    >
      <:col :let={asked} field={:sql} header="Query">{String.slice(asked.sql, 0, 160)}</:col>
      <:col field={:at} header="From" sortable={:asc} />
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

  defp works(params, _node) do
    Performance.works()
    |> Enum.map(&Map.merge(&1, %{kind: kind(&1.key), name: elem(&1.key, 1)}))
    |> chosen(params, &"#{&1.kind} #{&1.name}")
  end

  defp queries(params, _node, key) do
    statements = Map.new(Performance.statements(), &{&1.id, &1})

    key
    |> Performance.asked_by()
    |> Enum.filter(&is_map_key(statements, &1.statement))
    |> Enum.map(&Map.merge(&1, Map.take(statements[&1.statement], [:sql, :at])))
    |> chosen(params, &"#{&1.sql} #{&1.at}")
  end
end
