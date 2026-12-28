defmodule PluteusWeb.PerformanceLive do
  @moduledoc "What pages, jobs and queries cost, for an Administrator."

  use PluteusWeb, :surface

  alias Pluteus.Catalog.Profile
  alias Pluteus.Principals
  alias Pluteus.Principals.Principal
  alias PluteusWeb.Chrome
  alias PluteusWeb.Interface
  alias PluteusWeb.Performance
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Performance.Pages
  alias PluteusWeb.Performance.Plan
  alias PluteusWeb.Performance.Reading

  @shown 12
  @most_shown 5_000

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}
    %Principal{role: "administrator"} = Principals.get_principal(socket.assigns.principal_id)

    {:ok,
     socket
     |> assign(:identity, Interface.identity(socket.assigns.principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:announcement, "")}
  end

  @impl Phoenix.LiveView
  def handle_params(params, _uri, socket) do
    {:noreply, socket |> assign(:announcement, "") |> shown(socket.assigns.live_action, params)}
  end

  defp shown(socket, :overview, params) do
    works = Reading.works()
    queries = Reading.queries()
    show = one_of!(params["show"] || "works", works: "works", queries: "queries")

    {rows, text} =
      case show do
        :works -> {works, & &1.name}
        :queries -> {queries, &"#{Figures.place(&1.at)} #{&1.sql}"}
      end

    counts = %{works: length(works), queries: length(queries)}
    list = list(show, nil, rows, params, text)

    assign(socket,
      page_title: "Performance",
      about: Performance.about(),
      now: System.os_time(:millisecond),
      tiles: Reading.tiles(works),
      counts: counts,
      list: list,
      announcement: Pages.found_said(list, counts)
    )
  end

  defp shown(socket, :work, params) do
    key = work!(params["of"])
    work = Performance.work(key)
    rows = if work, do: Reading.queries_of(key, work.cost), else: []

    assign(socket,
      page_title: "#{Figures.name(key)} · Performance",
      key: key,
      work: work,
      all: Reading.database(),
      list: list(:asked, key, rows, params, &Figures.place(&1.at))
    )
  end

  defp shown(socket, :query, %{"id" => id}) do
    query = Reading.query(id)

    assign(socket,
      page_title: if(query, do: "#{Figures.place(query.at)} · Performance", else: "Performance"),
      query: query,
      plan: query && Plan.of(query.statement),
      asked_for: Reading.asked_for(id),
      whole: %{plan: false, sql: false}
    )
  end

  defp list(show, of, rows, params, text) do
    by = params["by"] || "database"
    find = params["find"] || ""

    {^by, field, label} =
      List.keyfind(Pages.orders(show), by, 0) || refused!("no order named #{inspect(by)}")

    direction =
      case params["way"] do
        nil -> Pages.first_direction(by)
        way -> one_of!(way, asc: "asc", desc: "desc")
      end

    found = Reading.chosen(rows, find, field, direction, text)
    shown = shown!(params["shown"])

    %{
      show: show,
      of: of,
      find: find,
      by: by,
      field: field,
      label: if(field in [:name, :at], do: "Database time", else: label),
      direction: direction,
      shown: shown,
      found: length(found),
      rows: Enum.take(found, shown)
    }
  end

  defp work!(param) when is_binary(param) do
    case Figures.from_param(param) do
      {:ok, key} -> key
      :error -> refused!("no work named #{inspect(param)}")
    end
  end

  defp work!(nil), do: refused!("no work named")

  defp shown!(nil), do: @shown

  defp shown!(stated) do
    case Integer.parse(stated) do
      {count, ""} when count in 1..@most_shown -> count
      _other -> refused!("shown must be a whole number from 1 to #{@most_shown}")
    end
  end

  defp one_of!(stated, known) do
    case List.keyfind(known, stated, 1) do
      {value, ^stated} -> value
      nil -> refused!("#{inspect(stated)} is not one of #{inspect(Keyword.values(known))}")
    end
  end

  defp refused!(reason), do: raise(Plug.BadRequestError, message: reason)

  @impl Phoenix.LiveView
  def handle_event("clear", _params, socket) do
    :ok = Performance.reset()
    {:noreply, push_patch(socket, to: ~p"/settings/performance")}
  end

  def handle_event("find", %{"find" => find}, socket) do
    to = Pages.address(socket.assigns.list, %{find: find, shown: @shown})
    {:noreply, push_patch(socket, to: to, replace: true)}
  end

  def handle_event("order", %{"by" => by}, socket) do
    to = Pages.address(socket.assigns.list, %{by: by, direction: Pages.first_direction(by)})
    {:noreply, push_patch(socket, to: to, replace: true)}
  end

  def handle_event("whole", %{"of" => of}, socket) do
    which = one_of!(of, plan: "plan", sql: "sql")
    {:noreply, assign(socket, :whole, Map.update!(socket.assigns.whole, which, &(!&1)))}
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      identity={@identity}
      library={@library}
      continuing={@continuing}
      contexts={@contexts}
      findings={@findings}
      socket={@socket}
      transport={@transport}
      announcement={@announcement}
      page="settings"
    >
      <div id="performance" class="mx-auto max-w-[70rem] px-4 py-6 sm:px-6">
        <Layouts.flash_group flash={@flash} />

        <Pages.overview
          :if={@live_action == :overview}
          about={@about}
          now={@now}
          tiles={@tiles}
          list={@list}
          counts={@counts}
        />
        <Pages.work :if={@live_action == :work} key={@key} work={@work} list={@list} all={@all} />
        <Pages.query
          :if={@live_action == :query}
          query={@query}
          plan={@plan}
          asked_for={@asked_for}
          whole={@whole}
        />
      </div>
    </Chrome.shell>
    """
  end
end
