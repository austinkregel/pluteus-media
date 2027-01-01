defmodule PluteusWeb.FindingsLive do
  @moduledoc "Every finding by group and kind, what waits for a decision, what is set aside and what is cleared."

  use PluteusWeb, :surface

  alias Pluteus.Assets
  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup.Sets
  alias Pluteus.Findings
  alias Pluteus.Findings.Registry
  alias PluteusWeb.Chrome
  alias PluteusWeb.Findings.Acts
  alias PluteusWeb.Findings.Checks
  alias PluteusWeb.Findings.Groups
  alias PluteusWeb.Findings.Listing
  alias PluteusWeb.Findings.Overview
  alias PluteusWeb.Findings.Parts
  alias PluteusWeb.Findings.Reread
  alias PluteusWeb.Findings.Runs
  alias PluteusWeb.Interface
  alias PluteusWeb.Pairs
  alias PluteusWeb.Performance.Figures

  @places 5
  @more_places 20
  @set_aside 50

  @titles %{index: "Findings", set_aside: "Set aside · Findings", cleared: "Cleared · Findings"}
  @states %{index: :open, set_aside: :set_aside, cleared: :cleared}

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    if connected?(socket), do: :ok = Assets.subscribe_checked()

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:identity, Interface.identity(socket.assigns.principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:announcement, "")
     |> assign(:list, nil)
     |> assign(:decided, nil)
     |> assign(:asking, nil)
     |> assign(:files_shown, %{})
     |> assign(:places_shown, @places)
     |> assign(:set_aside_shown, @set_aside)
     |> Runs.followed()}
  end

  @impl Phoenix.LiveView
  def handle_params(%{"pair" => id}, _uri, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/findings/pairs/#{id}")}

  def handle_params(params, _uri, %{assigns: %{live_action: list}} = socket) do
    socket = assign(socket, find: params |> Map.get("find", "") |> String.trim(), decided: nil)

    socket =
      if socket.assigns.list == list,
        do: socket,
        else: socket |> assign(list: list, page_title: Map.fetch!(@titles, list)) |> observed()

    {:noreply, socket |> listed() |> counted()}
  end

  defp counted(%{assigns: %{find: ""}} = socket), do: socket

  defp counted(%{assigns: %{listed: %{count: count}}} = socket),
    do: assign(socket, :announcement, Figures.counted(count, "finding", "findings"))

  @impl Phoenix.LiveView
  def handle_info({event, _id}, socket) when event in [:checked, :said_kind],
    do: {:noreply, Reread.asked(socket)}

  def handle_info(:reread, socket), do: {:noreply, observed(socket)}

  @impl Phoenix.LiveView
  def handle_event("find", %{"find" => find}, socket) do
    at = Overview.address(socket.assigns.live_action, String.trim(find))
    {:noreply, push_patch(socket, to: at, replace: true)}
  end

  def handle_event("act", %{"act" => act, "kind" => kind, "group" => key}, socket),
    do: {:noreply, acted(socket, Acts.named!(act), [{:group, kind, key}])}

  def handle_event("act-on-section", %{"section" => name}, socket) do
    {act, _said} = Overview.all(name)
    %{kinds: kinds} = Enum.find(Registry.sections(), &(&1.name == name))

    {:noreply, acted(socket, act, for({kind, _grouping} <- kinds, do: {:kind, kind}))}
  end

  def handle_event("reopen", %{"kind" => kind, "group" => key, "at" => at}, socket) do
    {:ok, moment, 0} = DateTime.from_iso8601(at)
    {:noreply, acted(socket, :reopen, [{:group, kind, key}], set_aside_at: moment)}
  end

  def handle_event("check-again", %{"asset" => asset_id}, socket),
    do: {:noreply, asked_to_check(socket, asset_id, [asset_id], " again")}

  def handle_event("check-again", %{"kind" => kind}, socket) do
    case Enum.find(socket.assigns.checks.damaged, &(Atom.to_string(&1.kind) == kind)) do
      %{to_check: [_ | _] = ids} -> {:noreply, asked_to_check(socket, kind, ids, " again")}
      _checked_meanwhile -> {:noreply, observed(socket)}
    end
  end

  def handle_event("verify-now", _params, socket) do
    case socket.assigns.checks.overdue.to_check do
      [_ | _] = ids -> {:noreply, asked_to_check(socket, "overdue", ids, "")}
      [] -> {:noreply, observed(socket)}
    end
  end

  def handle_event("more-files", %{"of" => of}, socket),
    do: {:noreply, socket |> update(:files_shown, &Checks.more(&1, of)) |> observed()}

  def handle_event("more-places", _params, socket),
    do: {:noreply, socket |> update(:places_shown, &(&1 + @more_places)) |> observed()}

  def handle_event("more-set-aside", _params, socket),
    do: {:noreply, update(socket, :set_aside_shown, &(&1 + @set_aside))}

  def handle_event("more-listed", _params, socket), do: {:noreply, further(socket)}

  @impl Phoenix.LiveView
  def handle_async(:check, {:ok, said}, socket),
    do: {:noreply, socket |> assign(asking: nil, announcement: said) |> observed()}

  def handle_async(:check, {:exit, reason}, socket) do
    {:noreply,
     socket
     |> assign(:asking, nil)
     |> observed()
     |> put_flash(:error, "Checks not queued · #{Acts.failure(reason)}")}
  end

  defp asked_to_check(%{assigns: %{asking: nil}} = socket, asking, ids, again) do
    said = "Checking #{Figures.counted(length(ids), "file", "files")}#{again}"

    socket
    |> assign(:asking, asking)
    |> start_async(:check, fn ->
      :ok = Assets.check_now(ids)
      said
    end)
  end

  defp asked_to_check(socket, _asking, _ids, _again), do: socket

  defp acted(socket, act, targets, opts \\ []) do
    outcome =
      act |> Acts.done(targets, socket.assigns.principal_id, opts) |> then(&Acts.said(act, &1))

    socket = socket |> observed() |> listed()

    case outcome do
      {:ok, said} ->
        assign(socket, decided: %{said: said, at: nil, opened: nil}, announcement: said)

      {:error, said} ->
        socket |> assign(:decided, nil) |> put_flash(:error, said)
    end
  end

  defp observed(socket) do
    now = DateTime.utc_now()
    profile = socket.assigns.profile

    socket
    |> assign(
      now: now,
      counts: Findings.counts(),
      outstanding: Chrome.outstanding(),
      checks: Checks.gathered(profile, socket.assigns.files_shown, now)
    )
    |> Runs.read(now)
    |> gathered(socket.assigns.live_action)
    |> Reread.done()
  end

  defp gathered(socket, :index) do
    profile = socket.assigns.profile

    %{places: places, first_pair: first_pair, counts: waiting} =
      Sets.places(profile, limit: socket.assigns.places_shown)

    assign(socket,
      overview: Findings.overview(profile),
      joined: Findings.groups(Groups.equated(), profile),
      places: places,
      first_pair: first_pair,
      waiting: waiting
    )
  end

  defp gathered(socket, :set_aside) do
    profile = socket.assigns.profile
    groups = Findings.groups_set_aside(profile)

    assign(socket,
      waiting: Sets.counts(),
      groups: groups,
      by: groups |> Enum.map(& &1.set_aside_by) |> Enum.uniq() |> Pairs.proposers(profile)
    )
  end

  defp gathered(socket, :cleared), do: assign(socket, :waiting, Sets.counts())

  defp listed(socket) do
    case page(socket, nil) do
      nil -> assign(socket, listed: nil, cleared_by: %{})
      page -> socket |> assign(:cleared_by, %{}) |> joined(page, nil)
    end
  end

  defp further(%{assigns: %{listed: listed}} = socket),
    do: joined(socket, page(socket, listed.next), listed)

  defp joined(socket, page, listed) do
    further = page |> Listing.of(socket.assigns.profile) |> Map.put(:count, page[:count])

    socket
    |> assign(
      :listed,
      if(listed, do: %{Listing.joined(listed, further) | count: further.count}, else: further)
    )
    |> update(:cleared_by, &Map.merge(&1, cleared_by(page.rows, socket.assigns)))
  end

  defp cleared_by(rows, %{live_action: :cleared, find: "", profile: profile}),
    do: rows |> Enum.map(& &1.finding.cleared_by) |> Enum.uniq() |> Pairs.proposers(profile)

  defp cleared_by(_rows, _assigns), do: %{}

  defp page(%{assigns: %{live_action: :cleared, find: ""}}, cursor),
    do: Findings.cleared(after: cursor)

  defp page(%{assigns: %{find: ""}}, _cursor), do: nil

  defp page(%{assigns: %{find: find, live_action: list, profile: profile}}, cursor),
    do: Findings.search(find, profile, state: Map.fetch!(@states, list), after: cursor)

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      identity={@identity}
      library={@library}
      continuing={@continuing}
      contexts={@contexts}
      findings={@outstanding}
      announcement={@announcement}
      socket={@socket}
      transport={@transport}
      page="findings"
    >
      <Layouts.flash_group flash={@flash} />
      <div id="findings" class="mx-auto flex max-w-[70rem] flex-col gap-6 px-4 py-6 sm:px-6">
        <Overview.header
          list={@live_action}
          counts={@counts}
          waiting={@waiting}
          checks={@checks}
          find={@find}
        />
        <Parts.decided :if={@decided} decided={@decided} />
        <Overview.results :if={@find != ""} listed={@listed} find={@find} />
        <%= if @find == "" do %>
          <%= if @live_action == :index do %>
            <Checks.damaged
              :if={@checks.damaged_count > 0}
              checks={@checks}
              asking={@asking}
              now={@now}
            />
            <Checks.overdue
              :if={@checks.overdue.count > 0}
              checks={@checks}
              asking={@asking}
              now={@now}
            />
            <Runs.runs runs={@runs} refused={@refused} now={@now} />
            <Overview.largest
              :if={@overview.largest != []}
              largest={@overview.largest}
              open={@counts.open}
            />
            <Overview.to_decide
              :if={@waiting.sets + @waiting.pairs > 0}
              places={@places}
              waiting={@waiting}
              first_pair={@first_pair}
            />
            <Overview.sections
              :if={@overview.sections != []}
              sections={@overview.sections}
              joined={@joined}
            />
          <% end %>
          <Overview.set_aside
            :if={@live_action == :set_aside}
            groups={@groups}
            shown={@set_aside_shown}
            count={@counts.set_aside}
            by={@by}
            now={@now}
          />
          <Overview.cleared
            :if={@live_action == :cleared}
            listed={@listed}
            count={@counts.cleared}
            by={@cleared_by}
            now={@now}
          />
        <% end %>
      </div>
    </Chrome.shell>
    """
  end
end
