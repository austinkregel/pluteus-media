defmodule PluteusWeb.FindingCopiesLive do
  @moduledoc "One place where files are held more than once, and the decision of which side it keeps."

  use PluteusWeb, :surface

  import PluteusWeb.Choice, only: [choice: 1]
  import PluteusWeb.Performance.Charts, only: [card: 1, heading: 1, shown: 1]

  alias Pluteus.Catalog.Profile
  alias Pluteus.Dedup.Sets
  alias PluteusWeb.Chrome
  alias PluteusWeb.Findings.Acts
  alias PluteusWeb.HeldTwice
  alias PluteusWeb.Interface
  alias PluteusWeb.OneByOne
  alias PluteusWeb.Standing
  alias PluteusWeb.Words

  @shown 50
  @most_shown 5_000
  @side_by_side 3
  @planned_unasked 50

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}
    principal = socket.assigns.principal_id

    {:ok,
     assign(socket,
       profile: profile,
       identity: Interface.identity(principal, profile),
       library: Chrome.library(),
       continuing: Chrome.continuing(principal, profile),
       contexts: Map.fetch!(session, "contexts"),
       transport: Interface.transport(session),
       device_id: session["device_id"],
       findings: Chrome.outstanding(),
       announcement: "",
       place: nil,
       chosen: MapSet.new(),
       choice: nil,
       plans: %{},
       planning?: false,
       deciding: nil,
       notice: nil,
       arriving: nil
     )}
  end

  @impl Phoenix.LiveView
  def handle_params(%{"key" => key} = params, _uri, socket) do
    socket = assign(socket, :shown, shown!(params))

    case socket.assigns do
      %{place: %{key: ^key}, arriving: nil} -> {:noreply, socket}
      %{} -> {:noreply, opened(socket, key)}
    end
  end

  defp shown!(params) do
    case params |> Map.get("shown", "#{@shown}") |> Integer.parse() do
      {count, ""} when count in 1..@most_shown ->
        count

      _other ->
        raise Plug.BadRequestError,
          message: "shown must be a whole number from 1 to #{@most_shown}"
    end
  end

  defp opened(%{assigns: %{arriving: arriving}} = socket, key) do
    case Sets.place(key, socket.assigns.profile) do
      {:ok, place} ->
        socket
        |> placed(place, MapSet.new(place.rows, & &1.id), nil)
        |> said(arriving)

      {:error, :no_such_place} ->
        gone(socket, if(arriving, do: arriving.said, else: "No longer held twice"))
    end
  end

  defp placed(socket, place, chosen, choice) do
    socket
    |> assign(
      page_title: HeldTwice.title(place),
      place: place,
      sides: HeldTwice.sides(place),
      chosen: chosen,
      choice: choice,
      plans: %{}
    )
    |> planned()
  end

  defp said(socket, nil), do: assign(socket, notice: nil, arriving: nil, announcement: "")

  defp said(socket, notice) do
    socket
    |> assign(notice: notice, arriving: nil, announcement: notice.said)
    |> OneByOne.focus_done()
  end

  defp gone(socket, kind \\ :info, said),
    do: socket |> put_flash(kind, said) |> push_navigate(to: ~p"/findings")

  defp planned(%{assigns: %{planning?: true}} = socket), do: socket

  defp planned(%{assigns: assigns} = socket) do
    with true <-
           connected?(socket) and is_nil(assigns.deciding) and assigns.chosen != MapSet.new(),
         side when is_binary(side) <-
           assigns.place
           |> to_plan(assigns.choice, MapSet.size(assigns.chosen))
           |> Enum.find(&(not is_map_key(assigns.plans, &1))) do
      %{place: %{key: key} = place, chosen: chosen, principal_id: principal} = assigns
      sets = chosen_sets(place, chosen)

      socket
      |> assign(:planning?, true)
      |> start_async({:plan, key, chosen, side}, fn ->
        Sets.plan(key, sets, {:keep, side}, principal)
      end)
    else
      _nothing_to_plan -> socket
    end
  end

  defp to_plan(%{different: 0} = place, _choice, _count), do: [HeldTwice.named_best(place)]

  defp to_plan(%{sides: sides}, choice, count) do
    asked = with {:keep, side} <- choice, do: side
    keys = Enum.map(sides, & &1.key)

    if count > @planned_unasked,
      do: Enum.filter(keys, &(&1 == asked)),
      else: Enum.sort_by(keys, &(&1 != asked))
  end

  defp chosen_sets(place, chosen), do: for(%{id: id} <- place.rows, id in chosen, do: id)

  @impl Phoenix.LiveView
  def handle_async({:plan, key, chosen, side}, outcome, socket) do
    socket = assign(socket, :planning?, false)

    case socket.assigns do
      %{place: %{key: ^key}, chosen: ^chosen} -> {:noreply, plan_told(socket, side, outcome)}
      %{} -> {:noreply, planned(socket)}
    end
  end

  defp plan_told(%{assigns: %{deciding: nil}} = socket, _side, {:ok, {:error, changed}})
       when elem(changed, 0) == :changed_meanwhile do
    said = HeldTwice.refused(changed, socket.assigns.place)

    case still_held(socket) do
      {:ok, socket} -> put_flash(socket, :error, said)
      :gone -> gone(socket, "No longer held twice")
    end
  end

  defp plan_told(socket, side, outcome) do
    plan =
      case outcome do
        {:ok, {:ok, plan}} -> {:ok, plan}
        {:ok, {:error, reason}} -> {:refused, HeldTwice.refused(reason, socket.assigns.place)}
        {:exit, reason} -> {:refused, "Not calculated · #{stopped(reason)}"}
      end

    socket |> update(:plans, &Map.put(&1, side, plan)) |> planned()
  end

  defp stopped({%{__exception__: true} = exception, _stack}), do: Exception.message(exception)
  defp stopped(reason), do: Exception.format_exit(reason)

  @impl Phoenix.LiveView
  def handle_event("toggle", %{"set" => id}, %{assigns: assigns} = socket) do
    chosen =
      if id in assigns.chosen,
        do: MapSet.delete(assigns.chosen, id),
        else: MapSet.put(assigns.chosen, id)

    {:noreply, chosen(socket, chosen)}
  end

  def handle_event("toggle-all", _params, %{assigns: assigns} = socket) do
    all = MapSet.new(assigns.place.rows, & &1.id)
    {:noreply, chosen(socket, if(assigns.chosen == all, do: MapSet.new(), else: all))}
  end

  def handle_event("choose", %{"choice" => choice}, socket),
    do: {:noreply, socket |> assign(:choice, choice!(choice, socket.assigns.place)) |> planned()}

  def handle_event("play", %{"copy" => copy}, socket) do
    shown =
      for row <- socket.assigns.place.rows,
          %{missing?: false, manifestation_id: id} <- row.copies,
          do: id

    {:noreply, OneByOne.play(socket, copy, shown)}
  end

  def handle_event("decide", _params, %{assigns: %{deciding: %{}}} = socket),
    do: {:noreply, socket}

  def handle_event("decide", %{"choice" => choice}, %{assigns: assigns} = socket) do
    %{place: %{key: key} = place, principal_id: principal} = assigns
    choice = choice!(choice, place)
    sets = chosen_sets(place, assigns.chosen)

    %{ref: ref} =
      Task.Supervisor.async_nolink(PluteusWeb.Tasks, fn ->
        Sets.decide(key, sets, choice, principal)
      end)

    {:noreply,
     assign(socket,
       choice: choice,
       deciding: %{ref: ref, sets: length(sets), place: place, choice: choice},
       notice: nil,
       announcement: deciding_said(length(sets))
     )}
  end

  defp deciding_said(sets), do: "Deciding #{Words.figures(sets)}"

  defp chosen(%{assigns: %{deciding: %{}}} = socket, _chosen), do: socket
  defp chosen(socket, chosen), do: socket |> assign(chosen: chosen, plans: %{}) |> planned()

  defp choice!("apart", _place), do: :apart

  defp choice!(side, place) do
    if Enum.any?(place.sides, &(&1.key == side)),
      do: {:keep, side},
      else: raise(ArgumentError, "#{inspect(side)} is not a side of this place")
  end

  @impl Phoenix.LiveView
  def handle_info({ref, outcome}, %{assigns: %{deciding: %{ref: ref} = decision}} = socket) do
    Process.demonitor(ref, [:flush])
    socket = assign(socket, deciding: nil, findings: Chrome.outstanding())

    {:noreply,
     if(socket.assigns.place.key == decision.place.key,
       do: decided(socket, outcome),
       else: decided_elsewhere(socket, decision, outcome)
     )}
  end

  def handle_info(
        {:DOWN, ref, :process, _pid, reason},
        %{assigns: %{deciding: %{ref: ref}}} = socket
      ) do
    {:noreply,
     socket
     |> assign(deciding: nil, announcement: "")
     |> put_flash(:error, "Not decided · #{stopped(reason)}")
     |> planned()}
  end

  defp decided(%{assigns: assigns} = socket, {:ok, outcome}) do
    %{place: place, choice: choice, profile: profile} = assigns
    notice = notice(place, choice, outcome)

    case {Sets.place(place.key, profile), place.next} do
      {{:ok, left}, _next} ->
        socket |> placed(left, MapSet.new(left.rows, & &1.id), nil) |> said(notice)

      {{:error, :no_such_place}, nil} ->
        gone(socket, notice.said)

      {{:error, :no_such_place}, next} ->
        socket |> assign(:arriving, notice) |> push_patch(to: ~p"/findings/copies/#{next}")
    end
  end

  defp decided(socket, {:error, reason}), do: refused(socket, reason)

  defp decided_elsewhere(socket, %{place: place, choice: choice}, {:ok, outcome}) do
    socket
    |> assign(:arriving, notice(place, choice, outcome))
    |> opened(socket.assigns.place.key)
  end

  defp decided_elsewhere(socket, %{place: place}, {:error, reason}) do
    socket
    |> opened(socket.assigns.place.key)
    |> put_flash(
      :error,
      "#{Words.isolated(HeldTwice.title(place))} #{undecided_said(reason, place)}"
    )
  end

  defp notice(place, choice, outcome),
    do: %{said: HeldTwice.done(place, choice, outcome), at: nil, opened: nil}

  defp refused(%{assigns: %{place: place}} = socket, reason) do
    case still_held(socket) do
      {:ok, socket} ->
        put_flash(socket, :error, Words.capitalized(undecided_said(reason, place)))

      :gone ->
        gone(socket, :error, Acts.none_left())
    end
  end

  defp still_held(%{assigns: assigns} = socket) do
    case Sets.place(assigns.place.key, assigns.profile) do
      {:ok, place} ->
        left = MapSet.new(place.rows, & &1.id)

        {:ok,
         socket
         |> placed(place, MapSet.intersection(assigns.chosen, left), still(assigns.choice, place))
         |> assign(:announcement, "")}

      {:error, :no_such_place} ->
        :gone
    end
  end

  defp undecided_said(reason, place),
    do: "not decided · #{reason |> HeldTwice.refused(place) |> Words.lowercased()}"

  defp still({:keep, side} = choice, place),
    do: if(Enum.any?(place.sides, &(&1.key == side)), do: choice)

  defp still(choice, _place), do: choice

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      identity={@identity}
      library={@library}
      continuing={@continuing}
      contexts={@contexts}
      findings={@findings}
      announcement={@announcement}
      socket={@socket}
      transport={@transport}
      page="findings"
    >
      <Layouts.flash_group flash={@flash} />
      <div
        :if={@place}
        id="copies"
        aria-busy={to_string(@deciding != nil)}
        class="mx-auto flex max-w-[70rem] flex-col gap-6 px-4 py-6 sm:px-6"
      >
        <.heading id="copies" trail={[{"Findings", ~p"/findings"}]} title={HeldTwice.title(@place)}>
          <:facts>
            <span
              :if={HeldTwice.different(@place)}
              id="copies-different"
              class={Standing.wash(:warning)}
            >
              {HeldTwice.different(@place)}
            </span>
            <span id="copies-held">{HeldTwice.held(@place)}</span>
            <span>Same bytes</span>
            <span>{Words.size(@place.bytes)} repeated</span>
            <span :if={missing(@place) > 0} id="copies-missing">
              {Words.figures(missing(@place))} missing
            </span>
          </:facts>
          <:actions>
            <OneByOne.steps
              id="copies-steps"
              position={@place.position}
              of={@place.of}
              nouns={{"place", "places"}}
              previous={@place.previous && ~p"/findings/copies/#{@place.previous}"}
              next={@place.next && ~p"/findings/copies/#{@place.next}"}
              disabled={@deciding != nil}
            />
          </:actions>
        </.heading>

        <OneByOne.pending id="copies-pending" said={@deciding && deciding_said(@deciding.sets)} />
        <OneByOne.done notice={@notice} />

        <.sets place={@place} sides={@sides} chosen={@chosen} shown={@shown} fixed={@deciding != nil} />

        <.decision
          place={@place}
          sides={@sides}
          count={MapSet.size(@chosen)}
          choice={@choice}
          plans={@plans}
          deciding={@deciding}
        />
      </div>
    </Chrome.shell>
    """
  end

  defp missing(%{rows: rows}),
    do: Enum.sum_by(rows, &Enum.count(&1.copies, fn c -> c.missing? end))

  attr :place, :map, required: true
  attr :sides, :list, required: true
  attr :chosen, :any, required: true
  attr :shown, :integer, required: true
  attr :fixed, :boolean, required: true, doc: "whether what is selected is being decided"

  defp sets(assigns) do
    %{place: place, shown: shown} = assigns
    {_one, several} = HeldTwice.nouns(place)

    assigns =
      assign(assigns,
        title: Words.capitalized(several),
        rows: Enum.take(place.rows, shown),
        discs?: Enum.any?(place.rows, &Enum.any?(&1.copies, fn c -> (c.disc || 1) > 1 end)),
        beside?: length(place.sides) <= @side_by_side,
        more: ~p"/findings/copies/#{place.key}?#{[shown: min(shown + @shown, @most_shown)]}"
      )

    ~H"""
    <.card id="copies-sets" title={@title} said={Words.figures(@place.sets)}>
      <:actions>
        <label class="flex min-h-control-height cursor-pointer items-center gap-3 text-body-sm text-on-surface-strong">
          All
          <input
            type="checkbox"
            id="copies-all"
            phx-click="toggle-all"
            checked={MapSet.size(@chosen) == @place.sets}
            disabled={@fixed}
            class="size-4 accent-[color:var(--sys-color-fill-solid)]"
          />
        </label>
      </:actions>

      <table
        :if={@beside?}
        id="copies-rows"
        class="w-full table-fixed text-start text-body-sm max-md:hidden"
      >
        <colgroup>
          <col class="w-14" />
          <col :for={_side <- @sides} />
          <col class="w-24" />
          <col class="w-16" />
        </colgroup>
        <thead class="text-on-surface-muted">
          <tr>
            <th scope="col"><span class="sr-only">Selected</span></th>
            <th
              :for={side <- @sides}
              scope="col"
              class="break-words py-2 pe-4 text-start font-regular"
            >
              <bdi>{side.beneath || side.label}</bdi>
            </th>
            <th scope="col" class="py-2 text-end font-regular">Size</th>
            <th scope="col"><span class="sr-only">Open</span></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} id={"row-#{row.id}"} class={ruled()}>
            <td>
              <.selected row={row} id={"set-#{row.id}"} chosen={@chosen} fixed={@fixed} />
            </td>
            <td :for={side <- @place.sides} class="py-2 pe-4">
              <.copies_of row={row} side={side} discs={@discs?} files={files?(row, side, @place)} />
            </td>
            <td class="whitespace-nowrap text-end tabular-nums text-on-surface-muted">
              {Words.size(row.size)}
            </td>
            <td class="text-end">
              <.opened_from row={row} id={"open-#{row.id}"} />
            </td>
          </tr>
        </tbody>
      </table>

      <ul id="copies-rows-narrow" class={@beside? && "md:hidden"}>
        <li
          :for={row <- @rows}
          id={"row-#{row.id}-narrow"}
          class={[ruled(), "flex items-start gap-1 py-2 pe-2 text-body-sm first:border-t-0"]}
        >
          <.selected row={row} id={"set-#{row.id}-narrow"} chosen={@chosen} fixed={@fixed} />
          <dl class="flex min-w-0 grow flex-col gap-2 py-2">
            <div :for={{side, called} <- Enum.zip(@place.sides, @sides)}>
              <dt class="break-words text-caption text-on-surface-muted">
                <bdi>{called.beneath || called.label}</bdi>
              </dt>
              <dd>
                <.copies_of row={row} side={side} discs={@discs?} files={files?(row, side, @place)} />
              </dd>
            </div>
          </dl>
          <div class="flex shrink-0 flex-col items-end">
            <span class="whitespace-nowrap py-2 tabular-nums text-on-surface-muted">
              {Words.size(row.size)}
            </span>
            <.opened_from row={row} id={"open-#{row.id}-narrow"} />
          </div>
        </li>
      </ul>

      <.shown
        :if={@place.sets > length(@rows)}
        id="copies-rows"
        shown={length(@rows)}
        of={@place.sets}
        more={@more}
        class="px-4"
      />
    </.card>
    """
  end

  defp ruled, do: "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"

  defp files?(row, side, place),
    do: place.sets > 1 and (side.kind == :copy or match?([_, _ | _], on_side(row, side)))

  defp on_side(row, side), do: Enum.filter(row.copies, &(&1.side == side.key))

  attr :row, :map, required: true
  attr :id, :string, required: true
  attr :chosen, :any, required: true
  attr :fixed, :boolean, required: true

  defp selected(assigns) do
    ~H"""
    <label
      for={@id}
      class="flex min-h-control-height w-12 shrink-0 cursor-pointer items-center justify-center"
    >
      <input
        type="checkbox"
        id={@id}
        phx-click="toggle"
        phx-value-set={@row.id}
        checked={@row.id in @chosen}
        disabled={@fixed}
        aria-label={
          @row.copies |> Enum.map(&Words.isolated(&1.name)) |> Enum.uniq() |> Words.listed()
        }
        class="size-4 accent-[color:var(--sys-color-fill-solid)]"
      />
    </label>
    """
  end

  attr :row, :map, required: true
  attr :side, :map, required: true
  attr :discs, :boolean, required: true
  attr :files, :boolean, required: true, doc: "whether each copy's file is said with it"

  defp copies_of(assigns) do
    assigns = assign(assigns, :copies, on_side(assigns.row, assigns.side))

    ~H"""
    <span :for={copy <- @copies} class="flex items-baseline gap-3">
      <span
        :if={copy.number}
        class="min-w-6 shrink-0 text-end tabular-nums text-on-surface-muted"
      >
        {numbered(copy, @discs)}
      </span>
      <span class="min-w-0">
        <span dir="auto" class="break-words text-on-surface-strong">{copy.name}</span>
        <span :if={copy.missing?} class="whitespace-nowrap text-on-surface-muted">· Missing</span>
        <bdi
          :if={@files and HeldTwice.path(copy)}
          class="block break-all font-mono text-caption text-on-surface-muted"
        >
          {HeldTwice.path(copy)}
        </bdi>
      </span>
    </span>
    """
  end

  defp numbered(%{disc: disc, number: number}, true) when is_integer(disc),
    do: "#{disc}.#{number}"

  defp numbered(%{number: number}, _one_disc), do: number

  attr :row, :map, required: true
  attr :id, :string, required: true

  defp opened_from(assigns) do
    assigns =
      assign(
        assigns,
        :copy,
        Enum.find(assigns.row.copies, &(&1.work_id && &1.category && !&1.missing?))
      )

    ~H"""
    <OneByOne.open
      :if={@copy}
      id={@id}
      work_id={@copy.work_id}
      manifestation_id={@copy.manifestation_id}
      category={@copy.category}
      name={@copy.name}
    />
    """
  end

  attr :place, :map, required: true
  attr :sides, :list, required: true
  attr :count, :integer, required: true
  attr :choice, :any, required: true
  attr :plans, :map, required: true
  attr :deciding, :map, required: true

  defp decision(%{place: %{different: 0}} = assigns) do
    side = HeldTwice.named_best(assigns.place)
    plan = assigns.plans[side]
    waits = waiting(assigns.count, {:keep, side}, plan)

    assigns =
      assign(assigns,
        side: side,
        waits: waits,
        going: if(assigns.count > 0, do: plan_said(plan, assigns.place))
      )

    ~H"""
    <.card
      id="copies-decision-card"
      title="Decision"
      said={"#{Words.figures(@count)} selected"}
    >
      <div id="copies-decision" class="flex flex-col gap-4 p-4">
        <div class="flex flex-col gap-1 text-body-sm text-on-surface-muted">
          <p :if={@going} id="copies-going" class="text-on-surface-strong">{@going}</p>
          <p id="copies-kept">{HeldTwice.kept(@place)}</p>
        </div>
        <div class="flex flex-wrap gap-2">
          <.button
            type="button"
            id="copies-join"
            phx-click="decide"
            phx-value-choice={@side}
            variant="primary"
            disabled={@deciding != nil or @count == 0 or @waits != nil}
            aria-describedby="copies-decision-card-said"
          >
            Join {HeldTwice.counted(@place, @count)}
          </.button>
          <.button
            type="button"
            id="copies-apart"
            phx-click="decide"
            phx-value-choice="apart"
            disabled={@deciding != nil or @count == 0}
          >
            Keep apart
          </.button>
          <.skip place={@place} deciding={@deciding} />
        </div>
      </div>
    </.card>
    """
  end

  defp decision(assigns) do
    plan = with {:keep, side} <- assigns.choice, do: assigns.plans[side]

    assigns =
      assign(assigns,
        waits: waiting(assigns.count, assigns.choice, plan),
        calculated: to_plan(assigns.place, assigns.choice, assigns.count)
      )

    ~H"""
    <.card
      id="copies-decision-card"
      title="Decision"
      said={"#{Words.figures(@count)} selected"}
    >
      <form
        id="copies-decision"
        phx-change="choose"
        phx-submit="decide"
        class="flex flex-col gap-4 p-4"
      >
        <fieldset class="flex min-w-0 flex-col gap-1" aria-labelledby="copies-decision-card-heading">
          <.choice
            :for={side <- @sides}
            id={"keep-#{side.key}"}
            name="choice"
            value={side.key}
            checked={@choice == {:keep, side.key}}
            disabled={@deciding != nil or match?({:refused, _}, @plans[side.key])}
            label={side.label}
            said={said_of(side, @place, @count > 0 && {side.key in @calculated, @plans[side.key]})}
          />
          <.choice
            id="keep-apart"
            name="choice"
            value="apart"
            checked={@choice == :apart}
            disabled={@deciding != nil}
            label={all_kept(@sides)}
            said={"Kept as #{Words.number(length(@sides))} #{elem(HeldTwice.nouns(@place), 1)} · not raised again"}
          />
        </fieldset>

        <div class="flex flex-wrap items-center justify-between gap-3">
          <div class="flex min-w-0 grow basis-64 flex-col gap-1 text-body-sm text-on-surface-muted">
            <p :if={@choice != :apart} id="copies-kept">{HeldTwice.kept(@place)}</p>
            <p :if={@waits && !@deciding} id="copies-decide-why">{@waits}</p>
          </div>
          <div class="flex flex-wrap gap-2">
            <.button
              type="submit"
              id="copies-decide"
              variant="primary"
              disabled={@deciding != nil or @count == 0 or @waits != nil}
              aria-describedby={
                if @waits && !@deciding, do: "copies-decide-why", else: "copies-decision-card-said"
              }
            >
              {decide_label(@choice, @count, @place)}
            </.button>
            <.skip place={@place} deciding={@deciding} />
          </div>
        </div>
      </form>
    </.card>
    """
  end

  defp waiting(0, _choice, _plan), do: nil
  defp waiting(_count, nil, _plan), do: "Needs a choice"
  defp waiting(_count, :apart, _plan), do: nil
  defp waiting(_count, {:keep, _side}, nil), do: "Calculating"
  defp waiting(_count, {:keep, _side}, {:refused, said}), do: said
  defp waiting(_count, {:keep, _side}, {:ok, _outcome}), do: nil

  defp said_of(side, _place, unplanned) when unplanned in [false, {false, nil}], do: side.beneath

  defp said_of(side, place, {_calculated, plan}) do
    [side.beneath, plan_said(plan, place)] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")
  end

  defp plan_said(nil, _place), do: "Calculating"
  defp plan_said({:refused, said}, _place), do: said
  defp plan_said({:ok, outcome}, place), do: HeldTwice.going(place, outcome)

  defp all_kept([_, _]), do: "Both"
  defp all_kept(sides), do: "All #{Words.number(length(sides))}"

  defp decide_label(nil, _count, _place), do: "Keep"
  defp decide_label(:apart, count, _place), do: "Keep #{Words.figures(count)} apart"

  defp decide_label({:keep, side}, count, place),
    do: "Keep #{Words.figures(count)} as #{HeldTwice.kept_as(place, side)}"

  attr :place, :map, required: true
  attr :deciding, :map, required: true

  defp skip(assigns) do
    ~H"""
    <.button :if={@deciding} type="button" id="copies-skip" disabled>Skip</.button>
    <.button
      :if={!@deciding && @place.next}
      id="copies-skip"
      patch={~p"/findings/copies/#{@place.next}"}
    >
      Skip
    </.button>
    <.button :if={!@deciding && !@place.next} id="copies-skip" navigate={~p"/findings"}>
      Skip
    </.button>
    """
  end
end
