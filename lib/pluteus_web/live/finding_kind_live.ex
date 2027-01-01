defmodule PluteusWeb.FindingKindLive do
  @moduledoc "One kind of finding by group, with what a person does to a group's files, and one finding in full."

  use PluteusWeb, :surface

  alias Pluteus.Catalog.Profile
  alias Pluteus.Findings
  alias Pluteus.Ingest.Affects
  alias Pluteus.Ingest.Finding
  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Ingest.Place
  alias Pluteus.Ingest.SayKind
  alias Pluteus.Repo
  alias PluteusWeb.Chrome
  alias PluteusWeb.Findings.Acts
  alias PluteusWeb.Findings.Affected
  alias PluteusWeb.Findings.Groups
  alias PluteusWeb.Findings.Kind
  alias PluteusWeb.Findings.Listing
  alias PluteusWeb.Findings.Parts
  alias PluteusWeb.Findings.Reread
  alias PluteusWeb.Findings.Runs
  alias PluteusWeb.Interface
  alias PluteusWeb.NotFoundError
  alias PluteusWeb.Pairs
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.Words

  @groups 10
  @more_groups 50

  @impl Phoenix.LiveView
  def mount(%{"kind" => kind}, session, socket) do
    if kind not in FindingWords.kinds() do
      raise NotFoundError, message: "#{inspect(kind)} is not a kind of finding"
    end

    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    {:ok,
     socket
     |> assign(:profile, profile)
     |> assign(:identity, Interface.identity(socket.assigns.principal_id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(announcement: "", decided: nil, working: nil)
     |> assign(kind: kind, groups_shown: @groups)
     |> assign(finding: nil, group: nil, key: nil, listed: nil)
     |> assign(except: MapSet.new(), sayable: [], say: nil)
     |> Runs.followed()}
  end

  @impl Phoenix.LiveView
  def handle_params(%{"finding" => id} = params, _uri, socket) do
    finding = finding!(id, socket.assigns.kind)

    {:noreply,
     socket
     |> assign(:decided, nil)
     |> assign(:finding, finding)
     |> assign(:say, params["say"])
     |> observed()}
  end

  def handle_params(params, _uri, socket) do
    {:noreply,
     socket
     |> assign(decided: nil, finding: nil, say: params["say"])
     |> chosen(params["group"] || only_group(socket.assigns))
     |> observed()}
  end

  defp only_group(%{kind: kind, profile: profile}) do
    case Findings.groups(kind, profile) do
      [only] -> only.key
      _none_or_several -> nil
    end
  end

  defp chosen(%{assigns: %{key: key}} = socket, key), do: socket
  defp chosen(socket, key), do: assign(socket, key: key, listed: nil, except: MapSet.new())

  defp finding!(id, kind) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         %Finding{kind: ^kind} = finding <- Repo.get(Finding, uuid) do
      finding
    else
      _none_of_this_kind ->
        raise NotFoundError, message: "no finding of the kind #{kind} is #{inspect(id)}"
    end
  end

  @impl Phoenix.LiveView
  def handle_info({:said_kind, _run_id}, socket), do: {:noreply, Reread.asked(socket)}
  def handle_info(:reread, socket), do: {:noreply, observed(socket)}

  @impl Phoenix.LiveView
  def handle_event("choose", params, %{assigns: %{finding: finding, sayable: sayable}} = socket) do
    socket = assign(socket, :say, offered(params["say"], sayable))
    {:noreply, if(finding, do: socket, else: assign(socket, :except, left_out(params)))}
  end

  def handle_event("more-groups", _params, socket),
    do: {:noreply, update(socket, :groups_shown, &(&1 + @more_groups))}

  def handle_event("more-files", _params, %{assigns: %{listed: %{next: nil}}} = socket),
    do: {:noreply, observed(socket)}

  def handle_event("more-files", _params, socket) do
    %{kind: kind, key: key, listed: listed, profile: profile} = socket.assigns
    further = kind |> Findings.page(key, after: listed.next) |> Listing.of(profile)
    {:noreply, assign(socket, :listed, Listing.joined(listed, further))}
  end

  def handle_event("act-on-kind", %{"act" => "number"}, socket),
    do: {:noreply, numbering(socket, {:kind, socket.assigns.kind}, [])}

  def handle_event("act-on-kind", %{"act" => act}, socket),
    do: {:noreply, acted(socket, Acts.named!(act), {:kind, socket.assigns.kind}, [])}

  def handle_event("act", %{"act" => act}, socket) do
    {target, opts} = target(socket.assigns)

    {:noreply,
     case act do
       "say" -> saying(socket, target, opts)
       "number" -> numbering(socket, target, opts)
       act -> acted(socket, Acts.named!(act), target, opts)
     end}
  end

  defp left_out(params) do
    [listed, except, chosen] =
      for name <- ~w(listed except chosen), do: params |> Map.get(name, []) |> MapSet.new()

    except |> MapSet.union(listed) |> MapSet.difference(chosen)
  end

  defp target(%{finding: %Finding{id: id}}), do: {{:findings, [id]}, []}

  defp target(%{kind: kind, key: key, except: except}),
    do: {{:group, kind, key}, [except: MapSet.to_list(except)]}

  defp acted(socket, act, target, opts) do
    outcome = Acts.said(act, Acts.done(act, [target], socket.assigns.principal_id, opts))
    socket |> observed() |> told(outcome)
  end

  defp told(socket, {:ok, said}), do: told(socket, {:ok, said, nil})

  defp told(socket, {:ok, said, opened}) do
    assign(socket,
      decided: Map.merge(%{said: said, at: nil, opened: nil}, opened || %{}),
      announcement: said
    )
  end

  defp told(socket, {:error, said}),
    do: socket |> assign(:decided, nil) |> put_flash(:error, said)

  defp saying(
         %{assigns: %{working: nil, say: say, principal_id: principal}} = socket,
         target,
         opts
       )
       when is_binary(say) do
    socket
    |> assign(:working, :say)
    |> start_async(:say, fn -> SayKind.start(principal, say, Findings.ids(target, opts)) end)
  end

  defp saying(socket, _target, _opts), do: socket

  defp numbering(%{assigns: %{working: nil, principal_id: principal}} = socket, target, opts) do
    named = socket.assigns.finding

    socket
    |> assign(:working, :number)
    |> start_async(:number, fn ->
      outcomes = target |> Findings.ids(opts) |> Enum.map(&numbered(&1, principal))
      {named, Enum.frequencies(outcomes)}
    end)
  end

  defp numbering(socket, _target, _opts), do: socket

  defp numbered(id, principal) do
    with [^id] <- Findings.ids({:findings, [id]}),
         {:ok, _position} <- Place.number_from_file_name(id, principal) do
      :numbered
    else
      [] -> :decided
      {:error, :position_taken} -> :taken
    end
  end

  @impl Phoenix.LiveView
  def handle_async(:say, {:ok, started}, socket) do
    {:noreply, socket |> assign(:working, nil) |> observed() |> told(started_said(started))}
  end

  def handle_async(:number, {:ok, {named, outcomes}}, socket) do
    socket = socket |> assign(:working, nil) |> observed()
    {:noreply, told(socket, numbered_said(named, outcomes, socket.assigns))}
  end

  def handle_async(work, {:exit, reason}, socket) do
    {:noreply,
     socket
     |> assign(:working, nil)
     |> observed()
     |> told({:error, "#{stopped(work)} · #{Acts.failure(reason)}"})}
  end

  defp stopped(:say), do: "Not added"
  defp stopped(:number), do: "Numbering stopped"

  defp started_said({:ok, run}), do: {:ok, "Adding #{Groups.counted(run.kind, run.total)}"}
  defp started_said({:error, :none_open}), do: {:error, "Already decided"}
  defp started_said({:error, :not_sayable}), do: {:error, "Not a kind all of them can be"}
  defp started_said({:error, {:underway, _runs}}), do: {:error, "Already being added"}

  defp numbered_said(nil, outcomes, _assigns) do
    numbered = Map.get(outcomes, :numbered, 0)
    left = left_said(outcomes)

    cond do
      numbered == 0 and left == nil -> {:error, "Already decided"}
      numbered == 0 -> {:error, left}
      true -> {:ok, Enum.join([episodes(numbered) | List.wrap(left)], " · ")}
    end
  end

  defp numbered_said(%Finding{detail: detail}, outcomes, assigns) do
    place = Kind.episode(detail)
    {name, at} = episode_held(assigns)

    case outcomes do
      %{numbered: 1} ->
        {:ok, "Numbered #{name} · #{place}", %{at: at, opened: "Open the episode"}}

      %{taken: 1} ->
        {:error, "#{name} not numbered · another episode holds #{place}"}

      _decided ->
        {:error, "Already decided"}
    end
  end

  defp episode_held(%{affected: affected, holdings: holdings}) do
    {:holding, work} = Enum.find(affected, &match?({:holding, _work}, &1))
    %{name: name, at: at} = Map.fetch!(holdings, work)
    {Words.isolated(name), at}
  end

  defp episodes(count), do: "#{Figures.counted(count, "episode", "episodes")} numbered"

  defp left_said(%{taken: 1}), do: "1 not numbered · place taken by another episode"

  defp left_said(%{taken: count}),
    do: "#{Figures.count(count)} not numbered · places taken by other episodes"

  defp left_said(_none), do: nil

  defp observed(socket) do
    now = DateTime.utc_now()

    socket
    |> assign(now: now, outstanding: Chrome.outstanding())
    |> followed_runs(now)
    |> read()
    |> Reread.done()
  end

  defp followed_runs(%{assigns: %{kind: kind}} = socket, now),
    do: if(kind == Groups.undecided(), do: Runs.read(socket, now), else: socket)

  defp read(%{assigns: %{finding: %Finding{id: id}, kind: kind, profile: profile}} = socket) do
    finding = finding!(id, kind)
    %{^id => affected} = Affects.of([finding])

    socket
    |> assign(
      page_title: "#{Groups.title(kind)} · Findings",
      finding: finding,
      affected: affected,
      holdings: Affected.holdings([affected], profile),
      by:
        [finding.set_aside_by, finding.cleared_by]
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Pairs.proposers(profile)
    )
    |> sayable([id])
  end

  defp read(%{assigns: %{kind: kind, key: key, profile: profile}} = socket) do
    groups = Findings.groups(kind, profile)
    group = Enum.find(groups, &(&1.key == key))

    socket
    |> assign(page_title: "#{Groups.title(kind)} · Findings", groups: groups, group: group)
    |> listed(group)
  end

  defp listed(socket, nil), do: assign(socket, listed: nil, except: MapSet.new())

  defp listed(%{assigns: %{kind: kind, key: key, profile: profile}} = socket, group) do
    socket
    |> update(:except, &still_open/1)
    |> assign(
      :listed,
      with nil <- still_listed(socket.assigns.listed) do
        kind |> Findings.page(key) |> Listing.of(profile)
      end
    )
    |> suggested(group)
  end

  defp still_open(ids) do
    if MapSet.size(ids) == 0,
      do: ids,
      else: MapSet.new(Findings.ids({:findings, MapSet.to_list(ids)}))
  end

  defp still_listed(nil), do: nil

  defp still_listed(listed) do
    open = listed |> Listing.ids() |> MapSet.new() |> still_open()

    case Enum.filter(listed.rows, &(&1.finding.id in open)) do
      [] -> nil
      rows -> %{listed | rows: rows}
    end
  end

  defp suggested(%{assigns: %{kind: kind, key: key, say: say}} = socket, group) do
    if kind == Groups.undecided(),
      do:
        socket
        |> assign(:say, say || Groups.likely(group))
        |> sayable(Findings.ids({:group, kind, key})),
      else: socket
  end

  defp sayable(%{assigns: %{kind: kind, say: say}} = socket, ids) do
    kinds = if kind == Groups.undecided(), do: SayKind.kinds(ids), else: []
    assign(socket, sayable: kinds, say: offered(say, kinds))
  end

  defp offered(say, kinds), do: if(say in kinds, do: say)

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
        <%= if @finding do %>
          <Kind.finding
            finding={@finding}
            affected={@affected}
            holdings={@holdings}
            sayable={@sayable}
            say={@say}
            by={@by}
            working={@working}
            now={@now}
          />
          <Parts.decided :if={@decided} decided={@decided} />
        <% else %>
          <Kind.header kind={@kind} groups={@groups} working={@working} now={@now} />
          <Parts.decided :if={@decided} decided={@decided} />
          <Runs.runs runs={@runs} refused={@refused} now={@now} />
          <Kind.groups
            :if={@groups != []}
            groups={@groups}
            shown={@groups_shown}
            chosen={@key}
          />
          <p
            :if={@key && !@group}
            id="kind-group-none"
            class="text-body-sm text-on-surface-muted"
          >
            None left open in this group
          </p>
          <Kind.group
            :if={@group}
            group={@group}
            listed={@listed}
            except={@except}
            sayable={@sayable}
            say={@say}
            working={@working}
            now={@now}
          />
        <% end %>
      </div>
    </Chrome.shell>
    """
  end
end
