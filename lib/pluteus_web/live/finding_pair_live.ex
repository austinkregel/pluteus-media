defmodule PluteusWeb.FindingPairLive do
  @moduledoc "One pair that may be the same thing, side by side, and the decision of what it is."

  use PluteusWeb, :surface

  import Ecto.Query, only: [from: 2]

  import PluteusWeb.Performance.Charts, only: [card: 1, ground: 0, heading: 1]

  alias Pluteus.Catalog.Cover
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Res
  alias Pluteus.Dedup.Agents
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Dedup.Sets
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Finding
  alias Pluteus.Lifecycle.Recycling
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Matching.Registry, as: Matching
  alias Pluteus.Playback
  alias Pluteus.Presentation
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.AgentPairs
  alias PluteusWeb.Chrome
  alias PluteusWeb.Compared
  alias PluteusWeb.Deciding
  alias PluteusWeb.Findings.Acts
  alias PluteusWeb.Interface
  alias PluteusWeb.Native
  alias PluteusWeb.OneByOne
  alias PluteusWeb.Pairs
  alias PluteusWeb.Picture
  alias PluteusWeb.Pictures
  alias PluteusWeb.Standing
  alias PluteusWeb.Words

  @called ["First", "Second"]
  @holdings [:manifestation, :digital_item]

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}
    principal = socket.assigns.principal_id

    if connected?(socket), do: :ok = Presentation.subscribe()

    {:ok,
     assign(socket,
       profile: profile,
       identity: Interface.identity(principal, profile),
       principal_name: Interface.principal_name(principal, profile),
       library: Chrome.library(),
       continuing: Chrome.continuing(principal, profile),
       contexts: Map.fetch!(session, "contexts"),
       transport: Interface.transport(session),
       device_id: session["device_id"],
       findings: Chrome.outstanding(),
       announcement: "",
       card: nil,
       notice: nil,
       arriving: nil
     )}
  end

  @impl Phoenix.LiveView
  def handle_params(%{"id" => id}, _uri, %{assigns: %{arriving: arriving}} = socket) do
    case found(id) do
      {:ok, candidate} ->
        {:noreply, socket |> shown(candidate) |> said(arriving)}

      {:error, why} ->
        {:noreply, gone(socket, if(arriving, do: arriving.said, else: why))}
    end
  end

  defp found(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Candidate{} = candidate <- Repo.get(Candidate, id) do
      paired(candidate)
    else
      _no_pair -> {:error, "Pair not found"}
    end
  end

  defp paired(%Candidate{left_id: left, right_id: right} = candidate) do
    halves =
      Repo.all(
        from r in Res,
          left_join: t in Tombstone,
          on: t.res_id == r.id,
          where: r.id in ^[left, right],
          select: %{kind: r.kind, purged?: not is_nil(t.res_id)}
      )

    cond do
      Enum.any?(halves, & &1.purged?) -> {:error, "No longer held"}
      alike?(halves) -> {:ok, candidate}
      true -> {:error, "Pair not found"}
    end
  end

  defp alike?(halves) do
    Enum.any?([@holdings, Agents.kinds()], fn kinds -> Enum.all?(halves, &(&1.kind in kinds)) end)
  end

  defp shown(%{assigns: %{profile: profile, principal_id: principal}} = socket, candidate) do
    card = Pairs.card(candidate, profile)
    seen = told_apart(card)
    compared = Compared.of(card)
    [first, _second] = card.halves

    socket
    |> assign(
      page_title: first.name,
      card: card,
      seen: seen,
      compared: compared,
      position: position(candidate),
      decided: decided_by(candidate, profile),
      equation: equation(candidate),
      deciding: if(restorable?(candidate), do: Deciding.open(seen, principal)),
      opened: opened_as(card, compared, principal, profile)
    )
    |> pictured()
  end

  defp restorable?(%Candidate{moved: %{"recycled" => recycled}}) do
    Repo.aggregate(from(r in Recycling, where: r.id in ^recycled), :count) == length(recycled)
  end

  defp restorable?(%Candidate{moved: nil}), do: true

  defp position(%Candidate{decision: nil, id: id}) do
    case Sets.pair(id) do
      {:ok, position} -> position
      {:error, :no_such_pair} -> nil
    end
  end

  defp position(%Candidate{}), do: nil

  defp decided_by(%Candidate{decision: nil}, _profile), do: nil

  defp decided_by(%Candidate{decided_by: principal, signal: signal} = candidate, profile) do
    day = day(candidate.decided_at)

    case {Repo.get!(Principal, principal).role, signal} do
      {"system", :matching} ->
        %{how: "Joined by matching", said: day}

      {"system", :shared_name} ->
        %{how: "Joined by name", said: day}

      _someone ->
        %{how: "Decided", said: "#{Pairs.proposer(principal, profile) || "No person"} · #{day}"}
    end
  end

  defp day(at), do: at |> DateTime.to_date() |> Date.to_iso8601() |> Words.date()

  defp equation(%Candidate{id: id}) do
    Repo.all(
      from f in Finding.in_state(Finding, :open),
        where: f.kind == "equated" and f.detail["candidate"] == ^id,
        select: f.id
    )
  end

  defp told_apart(%{kind: :holdings, halves: [%{label: same}, %{label: same}]} = card),
    do: called(card, :label)

  defp told_apart(%{kind: :agents, halves: [%{name: same}, %{name: same}]} = card),
    do: called(card, :name)

  defp told_apart(card), do: card

  defp called(card, as) do
    halves = Enum.zip_with(card.halves, @called, &Map.replace!(&1, as, &2))
    %{card | halves: halves}
  end

  defp opened_as(%{kind: :agents, halves: halves}, _compared, _principal, _profile),
    do: Map.new(halves, &{&1.id, {:page, &1.at}})

  defp opened_as(%{halves: halves}, compared, principal, profile) do
    Map.new(halves, fn half ->
      if compared.at_hand[half.id] and presents?(half, principal, profile),
        do: {half.id, :copy},
        else: {half.id, {:page, page_of(half)}}
    end)
  end

  defp presents?(%{work_id: work, category: category} = half, principal, profile)
       when is_binary(work) and is_binary(category) do
    OneByOne.names_copy?(category) or
      Playback.manifestation_for(work, principal, profile) == half.manifestation_id
  end

  defp presents?(_uncatalogued, _principal, _profile), do: false

  defp page_of(%{id: id, manifestation_id: id}), do: "/#{Native.paths().manifestation}/#{id}"
  defp page_of(%{id: id}), do: "/#{Native.paths().digital_item}/#{id}"

  defp pictured(%{assigns: %{card: %{kind: :agents}}} = socket),
    do: assign(socket, covers: MapSet.new(), pictures: %{})

  defp pictured(%{assigns: %{card: %{halves: halves}, compared: compared}} = socket) do
    worn = Map.new(halves, &{&1.id, compared.albums[&1.id] || &1.own_work_id || &1.work_id})
    covers = worn |> Map.values() |> Enum.reject(&is_nil/1) |> Cover.for_works()

    {covered, bare} = Enum.split_with(halves, &is_map_key(covers, worn[&1.id]))

    pictures =
      Map.merge(
        Pictures.of(Enum.map(covered, &{&1.id, covers[worn[&1.id]]}), "image-320"),
        Pictures.of_holdings(Enum.map(bare, &{&1.id, &1.manifestation_id}), "image-320")
      )

    assign(socket, covers: MapSet.new(covered, & &1.id), pictures: pictures)
  end

  defp said(socket, nil), do: assign(socket, notice: nil, arriving: nil, announcement: "")

  defp said(socket, notice) do
    socket
    |> assign(notice: notice, arriving: nil, announcement: notice.said)
    |> OneByOne.focus_done()
  end

  defp gone(socket, kind \\ :info, said),
    do: socket |> put_flash(kind, said) |> push_navigate(to: ~p"/findings")

  @impl Phoenix.LiveView
  def handle_event("deciding", %{"pair" => id} = params, %{assigns: %{card: %{id: id}}} = socket) do
    %{seen: seen, principal_id: principal} = socket.assigns
    {:noreply, update(socket, :deciding, &Deciding.changed(&1, seen, params, principal))}
  end

  def handle_event("decide", %{"pair" => id} = params, %{assigns: %{card: %{id: id}}} = socket) do
    %{card: card, principal_id: principal, equation: equation} = socket.assigns
    socket = clear_flash(socket)

    cleared = fn ->
      for finding <- equation, do: {:ok, _} = Ingest.clear_finding(finding, principal)
    end

    if stands?(card.candidate),
      do: {:noreply, card |> Deciding.decide(params, principal, cleared) |> decided(socket)},
      else: {:noreply, decided({:error, :decided_meanwhile}, socket)}
  end

  def handle_event("seen", _params, %{assigns: %{equation: equation} = assigns} = socket) do
    outcome = Acts.said(:seen, Acts.done(:seen, [{:findings, equation}], assigns.principal_id))
    socket = assign(socket, equation: [], findings: Chrome.outstanding())

    {:noreply,
     case outcome do
       {:ok, notice} -> said(socket, notice)
       {:error, said} -> socket |> said(nil) |> put_flash(:error, said)
     end}
  end

  def handle_event("play", %{"copy" => copy}, %{assigns: assigns} = socket) do
    shown =
      for half <- assigns.card.halves, assigns.opened[half.id] == :copy, do: half.manifestation_id

    {:noreply, OneByOne.play(socket, copy, shown)}
  end

  defp stands?(%Candidate{id: id, decision: decision, decided_at: at}),
    do: match?(%Candidate{decision: ^decision, decided_at: ^at}, Repo.get(Candidate, id))

  defp decided({:ok, notice}, %{assigns: %{position: position, card: %{id: id}}} = socket) do
    socket = assign(socket, :findings, Chrome.outstanding())

    case position do
      nil ->
        {:ok, candidate} = found(id)
        socket |> shown(candidate) |> said(notice)

      %{next: nil} ->
        gone(socket, notice.said)

      %{next: next} ->
        socket |> assign(:arriving, notice) |> push_patch(to: ~p"/findings/pairs/#{next}")
    end
  end

  defp decided({:error, {:stands, said}}, socket),
    do: put_flash(socket, :error, "Not decided · #{Words.lowercased(said)}")

  defp decided({:error, :decided_meanwhile}, %{assigns: %{card: %{id: id}}} = socket) do
    case found(id) do
      {:ok, candidate} ->
        socket
        |> assign(:findings, Chrome.outstanding())
        |> shown(candidate)
        |> said(nil)
        |> put_flash(:error, Acts.none_left())

      {:error, _why} ->
        gone(socket, :error, Acts.none_left())
    end
  end

  @impl Phoenix.LiveView
  def handle_info({:presentation, subject}, %{assigns: %{pictures: pictures}} = socket) do
    if MapSet.member?(Pictures.subjects(pictures), subject),
      do: {:noreply, pictured(socket)},
      else: {:noreply, socket}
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
      announcement={@announcement}
      socket={@socket}
      transport={@transport}
      page="findings"
    >
      <Layouts.flash_group flash={@flash} />
      <div
        :if={@card}
        id="pair"
        class="mx-auto flex max-w-[70rem] flex-col gap-6 px-4 py-6 sm:px-6"
      >
        <.heading id="pair" trail={[{"Findings", ~p"/findings"}]} title={@page_title}>
          <:facts>
            <span :if={@decided} id="pair-standing" class={Standing.quiet()}>{@decided.how}</span>
            <span>{counted(@card)}</span>
            <span>{happened(@card, @compared)}</span>
            <span>{@card.attempted}</span>
            <span>{if @decided, do: @decided.said, else: day(@card.candidate.detected_at)}</span>
          </:facts>
          <:actions>
            <.button :if={@equation != []} type="button" id="pair-seen" phx-click="seen">
              Mark seen
            </.button>
            <OneByOne.steps
              :if={@position}
              id="pair-steps"
              position={@position.position}
              of={@position.of}
              nouns={{"pair", "pairs"}}
              previous={@position.previous && ~p"/findings/pairs/#{@position.previous}"}
              next={@position.next && ~p"/findings/pairs/#{@position.next}"}
            />
          </:actions>
        </.heading>

        <OneByOne.done notice={@notice} />

        <div class="grid gap-6 lg:grid-cols-2">
          <.half
            :for={{half, called} <- Enum.zip(@card.halves, called())}
            half={half}
            called={called}
            kind={@card.kind}
            beneath={@compared.beneath[half.id]}
            picture={@pictures[half.id]}
            covered={half.id in @covers}
            opened={@opened[half.id]}
          />
        </div>

        <.compared rows={@compared.rows} />

        <.decision
          card={@seen}
          deciding={@deciding}
          position={@position}
          principal_name={@principal_name}
        />
      </div>
    </Chrome.shell>
    """
  end

  defp called, do: @called

  defp counted(%{kind: :agents, words: %{noun: noun}}), do: "2 #{AgentPairs.nouns(noun)}"

  defp counted(%{halves: [%{category: category}, %{category: category}]})
       when is_binary(category) do
    if category in Surfaces.drawn_categories(),
      do: "2 #{Surfaces.category_icon(category).counted}",
      else: "2 files"
  end

  defp counted(_differing), do: "2 files"

  defp happened(%{candidate: %{decision: nil, signal: :external_identifier}} = card, compared) do
    schemes = Matching.schemes()

    case for(
           %{verdict: :same, key: key, label: label} <- compared.rows,
           key in schemes,
           do: label
         ) do
      [] -> card.happened
      labels -> "Same #{Words.listed(labels)}"
    end
  end

  defp happened(%{candidate: %{decision: :distinct}}, _compared), do: "Not the same"
  defp happened(card, _compared), do: card.happened

  attr :half, :map, required: true
  attr :called, :string, required: true
  attr :kind, :atom, required: true
  attr :beneath, :string, required: true
  attr :picture, :map, required: true
  attr :covered, :boolean, required: true
  attr :opened, :any, required: true

  defp half(assigns) do
    assigns =
      assign(assigns, id: "half-#{assigns.half.id}", mark: mark(assigns.kind, assigns.half))

    ~H"""
    <section
      id={@id}
      aria-labelledby={"#{@id}-called #{@id}-name"}
      class={[ground(), "flex items-center gap-4 p-4"]}
    >
      <span class={[
        "flex shrink-0 items-center justify-center overflow-hidden rounded-md bg-surface-overlay",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
        framed(@mark.class, @covered)
      ]}>
        <Picture.picture id={"#{@id}-picture"} picture={@picture}>
          <.icon name={@mark.glyph} class={@mark.ink} />
        </Picture.picture>
      </span>
      <div class="flex min-w-0 flex-col items-start gap-1">
        <span id={"#{@id}-called"} class="text-caption text-on-surface-muted">{@called}</span>
        <.link
          id={"#{@id}-name"}
          navigate={@half.at}
          dir="auto"
          class="flex min-h-control-height max-w-full items-center break-words text-body-lg font-semibold text-on-surface-strong hover:underline"
        >
          {@half.name}
        </.link>
        <span
          :if={beneath_name(@half)}
          class="max-w-full break-words text-body-sm text-on-surface-muted"
        >
          {beneath_name(@half)}
        </span>
        <span :if={@beneath} class="max-w-full break-words text-body-sm text-on-surface-muted">
          {@beneath}
        </span>
        <div class="mt-2">
          <OneByOne.open
            :if={@opened == :copy}
            id={"#{@id}-open"}
            work_id={@half.work_id}
            manifestation_id={@half.manifestation_id}
            category={@half.category}
            name={@half.name}
            labelled
          />
          <.button
            :if={match?({:page, _}, @opened)}
            id={"#{@id}-open"}
            href={elem(@opened, 1)}
            target="_blank"
            aria-label={"Open #{Words.isolated(@half.name)}"}
            variant="subtle"
          >
            Open
          </.button>
        </div>
      </div>
    </section>
    """
  end

  defp beneath_name(%{credited: _on}), do: nil
  defp beneath_name(%{label: label, name: name}), do: if(label != Words.isolated(name), do: label)

  defp mark(:agents, _half), do: %{glyph: "hero-user", class: nil, ink: "text-on-surface-muted"}

  defp mark(:holdings, %{category: category}) do
    if category in Surfaces.drawn_categories() do
      %{glyph: glyph, class: class} = Surfaces.category_icon(category)
      %{glyph: glyph, class: class, ink: Picture.hue(class)}
    else
      %{glyph: "state-not-yet-examined", class: nil, ink: "text-on-surface-muted"}
    end
  end

  defp framed("video", false), do: "aspect-video w-32 sm:w-40"
  defp framed(class, _covered) when class in ["video", "text", "package"], do: "aspect-[2/3] w-24"
  defp framed(_class, _covered), do: "aspect-square w-24"

  attr :rows, :list, required: true

  defp compared(assigns) do
    ~H"""
    <.card id="pair-compared" title="Compared" said={verdicts(@rows)}>
      <table class="w-full table-fixed text-start text-body-sm max-md:hidden">
        <colgroup>
          <col class="w-44" />
          <col />
          <col />
          <col class="w-32" />
        </colgroup>
        <thead class="text-caption text-on-surface-muted">
          <tr>
            <th scope="col"><span class="sr-only">Compared</span></th>
            <th :for={called <- called()} scope="col" class="py-2 pe-4 text-start font-regular">
              {called}
            </th>
            <th scope="col"><span class="sr-only">Same or not</span></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} id={"compared-#{row.key}"} class={ruled()}>
            <th scope="row" class="px-4 py-2 text-start font-regular text-on-surface-muted">
              {row.label}
            </th>
            <td :for={stated <- row.stated} class="break-words py-2 pe-4">
              <.stated said={stated} verdict={row.verdict} of={row.key} />
            </td>
            <td class={["py-2 pe-4", ink(row.verdict)]}>{verdict(row.verdict)}</td>
          </tr>
        </tbody>
      </table>

      <ul class="md:hidden">
        <li
          :for={row <- @rows}
          id={"compared-#{row.key}-narrow"}
          class={[ruled(), "flex flex-col gap-1 px-4 py-2 text-body-sm first:border-t-0"]}
        >
          <span class="flex justify-between gap-4">
            <span class="text-on-surface-muted">{row.label}</span>
            <span class={ink(row.verdict)}>{verdict(row.verdict)}</span>
          </span>
          <.stated :if={row.verdict == :same} said={hd(row.stated)} verdict={:same} of={row.key} />
          <dl :if={row.verdict != :same} class="flex flex-col gap-1">
            <div :for={{called, stated} <- Enum.zip(called(), row.stated)} class="flex gap-3">
              <dt class="w-14 shrink-0 text-on-surface-muted">{called}</dt>
              <dd class="min-w-0 break-words">
                <.stated said={stated} verdict={row.verdict} of={row.key} />
              </dd>
            </div>
          </dl>
        </li>
      </ul>
    </.card>
    """
  end

  attr :said, :string, required: true
  attr :verdict, :atom, required: true
  attr :of, :string, required: true, doc: "what is stated"

  defp stated(%{said: nil, of: measured} = assigns) when measured in ["length", "size"],
    do: ~H|<span class="text-on-surface-muted">Not measured</span>|

  defp stated(%{said: nil} = assigns),
    do: ~H|<span class="text-on-surface-muted">Not stated</span>|

  defp stated(assigns), do: ~H"<bdi class={ink(@verdict)}>{@said}</bdi>"

  defp ink(:differs), do: "text-on-surface-strong"
  defp ink(_same_or_stated_once), do: "text-on-surface-muted"

  defp verdict(:same), do: "Same"
  defp verdict(:differs), do: "Differs"
  defp verdict(:stated_once), do: "One only"

  defp verdicts(rows) do
    counts = Enum.frequencies_by(rows, & &1.verdict)

    [
      {counts[:same], "the same"},
      {counts[:differs], if(counts[:differs] == 1, do: "differs", else: "differ")},
      {counts[:stated_once], "in one only"}
    ]
    |> Enum.reject(fn {count, _said} -> is_nil(count) end)
    |> Enum.map_join(" · ", fn {count, said} -> "#{count} #{said}" end)
  end

  defp ruled, do: "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"

  attr :card, :map, required: true
  attr :deciding, :map, required: true
  attr :position, :map, required: true
  attr :principal_name, :string, required: true

  defp decision(%{deciding: nil} = assigns) do
    ~H"""
    <.card id="pair-decision" title="Decision">
      <div class="flex flex-col gap-1 p-4">
        <p class="text-body-md text-on-surface-strong">
          {Map.fetch!(@card.words.levels, @card.candidate.decision)}
        </p>
        <p class="text-body-sm text-on-surface-muted">Emptied from the recycle bin</p>
      </div>
    </.card>
    """
  end

  defp decision(assigns) do
    ~H"""
    <form
      id={"deciding-#{@card.id}"}
      phx-change="deciding"
      phx-submit="decide"
      class="grid items-start gap-6 lg:grid-cols-2"
    >
      <input type="hidden" name="pair" value={@card.id} />
      <.card id="pair-decision" title="Decision">
        <fieldset
          class="flex min-w-0 flex-col gap-1 p-4"
          aria-labelledby="pair-decision-heading"
        >
          <Deciding.level_choices card={@card} deciding={@deciding} distinct />
        </fieldset>
      </.card>

      <div class="flex min-w-0 flex-col gap-6">
        <.card :if={@deciding.level != :distinct} id="pair-name" title="Name kept">
          <fieldset class="flex min-w-0 flex-col gap-1 p-4" aria-labelledby="pair-name-heading">
            <Deciding.name_choices card={@card} deciding={@deciding} />
          </fieldset>
        </.card>

        <div class="flex flex-col gap-3">
          <div class="flex flex-wrap gap-2">
            <Deciding.decide_button card={@card} deciding={@deciding} variant="primary" />
            <.button
              :if={@position && @position.next}
              id="pair-skip"
              patch={~p"/findings/pairs/#{@position.next}"}
            >
              Skip
            </.button>
            <.button :if={@position && !@position.next} id="pair-skip" navigate={~p"/findings"}>
              Skip
            </.button>
          </div>
          <Deciding.recorded card={@card} deciding={@deciding} principal_name={@principal_name} />
        </div>
      </div>
    </form>
    """
  end
end
