defmodule PluteusWeb.SelectionBar do
  @moduledoc """
  What a person can do with the holdings they selected on a browse surface, as the
  Results boards draw it ([spec-10] §15.2): how many are selected, the actions, who each
  correction is recorded against, and Clear.

  Five actions. *The same thing…* is offered for exactly two, and raises them as a pair
  to decide on the findings surface. Naming who made them, setting a date and putting them
  in a set each open a panel beneath the bar whose one commit is its strong button.
  *Verify now* queues a check of their bytes at once and says so.

  The bar keeps what a panel holds — what was typed, who was chosen, which set — and the
  surface keeps what is selected. When an action is done the bar tells the surface what
  to say, and the surface draws its rows again. A maker named or a date set is kept against
  the surface's `address`, which the surface gives the bar, so it can be undone from there.

  Naming who made them is said in the words of the kind of thing they are, and is not
  offered where they are of several kinds, of none, or of a kind that credits no maker:
  the control is there, disabled, and the reason is said beside it (§17.3).
  """

  use PluteusWeb, :live_component

  import PluteusWeb.Choice, only: [choice: 1]

  alias Pluteus.Bulk
  alias Pluteus.Listening.Corrections
  alias Pluteus.Sets
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Words

  @impl Phoenix.LiveComponent
  def mount(socket) do
    {:ok,
     assign(socket,
       acting: nil,
       find: "",
       found: [],
       chosen: nil,
       date: "",
       set: nil,
       set_name: "",
       refused: nil
     )}
  end

  @impl Phoenix.LiveComponent
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    selected = socket.assigns.selected

    {:ok,
     socket
     |> assign(:maker, Bulk.maker(selected))
     |> opened(socket.assigns.acting)}
  end

  # What an open panel states about the selection is read when it opens and again when the
  # selection under it changes, so it is never about holdings no longer selected.
  defp opened(socket, :maker) do
    case socket.assigns.maker do
      {:ok, %{role: role}} ->
        assign(socket, :named, Bulk.named(socket.assigns.selected, role, socket.assigns.profile))

      {:refused, _why} ->
        assign(socket, acting: nil)
    end
  end

  defp opened(socket, :date), do: assign(socket, :dates, Bulk.dates(socket.assigns.selected))
  defp opened(socket, :set), do: assign(socket, :sets, Sets.all(socket.assigns.profile))
  defp opened(socket, nil), do: socket

  @impl Phoenix.LiveComponent
  def handle_event("open", %{"panel" => panel}, socket) do
    acting = panel!(panel)

    acting = if socket.assigns.acting == acting, do: nil, else: acting

    {:noreply,
     socket
     |> assign(acting: acting, refused: nil, find: "", found: [], chosen: nil, date: "")
     |> assign(set: nil, set_name: "")
     |> opened(acting)}
  end

  def handle_event("cancel", _params, socket),
    do: {:noreply, assign(socket, acting: nil, refused: nil)}

  def handle_event("same", _params, socket) do
    %{selected: selected, principal_id: principal} = socket.assigns

    case Bulk.propose(principal, selected) do
      {:ok, pair} ->
        send(self(), {:selection, {:proposed, pair}})
        {:noreply, socket}

      {:error, reason} ->
        send(self(), {:selection, {:refused, proposal_refused(reason, socket.assigns.names)}})
        {:noreply, socket}
    end
  end

  def handle_event("maker-find", %{"find" => term}, socket) do
    {:noreply,
     assign(socket, find: term, found: Corrections.known(:credited, term, socket.assigns.profile))}
  end

  def handle_event("maker-pick", %{"id" => id} = params, socket) do
    agent =
      case id do
        "" -> %{id: nil, name: params |> Map.fetch!("name") |> String.trim()}
        id -> Enum.find(socket.assigns.found, &(&1.id == id)) || raise "#{id} was not offered"
      end

    {:noreply, assign(socket, chosen: %{id: agent.id, name: agent.name}, find: "", found: [])}
  end

  def handle_event("maker-unpick", _params, socket), do: {:noreply, assign(socket, chosen: nil)}

  def handle_event("maker-name", _params, %{assigns: %{chosen: nil}} = socket),
    do: {:noreply, assign(socket, refused: "Choose who first.")}

  def handle_event("maker-name", _params, socket) do
    %{selected: selected, principal_id: principal, chosen: chosen, address: address} =
      socket.assigns

    case Bulk.name_maker(principal, selected, chosen, address) do
      {:ok, change} ->
        done(
          socket,
          "#{Words.isolated(chosen.name)} is named on #{Words.number(length(selected))}.",
          change
        )

      {:error, refused} ->
        {:noreply, assign(socket, refused: Enum.map_join(refused, " ", &elem(&1, 1)))}
    end
  end

  def handle_event("date-change", %{"date" => date}, socket),
    do: {:noreply, assign(socket, date: date, refused: nil)}

  def handle_event("date-set", %{"date" => date}, socket) do
    %{selected: selected, principal_id: principal, address: address} = socket.assigns

    case Bulk.set_date(principal, selected, date, address) do
      {:ok, change} ->
        done(
          socket,
          "The date #{date |> String.trim() |> Words.date()} is set on #{Words.number(length(selected))}.",
          change
        )

      {:error, :not_a_date} ->
        {:noreply,
         assign(socket,
           date: date,
           refused: "Write the date as a year, a month or a day, such as 1943-03-14."
         )}

      {:error, {:holds_nothing, work}} ->
        {:noreply,
         assign(socket,
           date: date,
           refused:
             "#{Words.isolated(Map.fetch!(socket.assigns.names, work))} is held as no edition, so there is nothing to date."
         )}
    end
  end

  def handle_event("set-change", params, socket) do
    {:noreply,
     assign(socket,
       set: Map.get(params, "set", socket.assigns.set),
       set_name: Map.get(params, "name", socket.assigns.set_name),
       refused: nil
     )}
  end

  def handle_event("set-add", _params, %{assigns: %{set: nil}} = socket),
    do: {:noreply, assign(socket, refused: "Choose a set first.")}

  def handle_event("set-add", _params, socket) do
    %{selected: selected, principal_id: principal, set: set, set_name: name} = socket.assigns
    into = if set == "new", do: {:new, name}, else: {:set, offered_set!(socket, set).id}

    case Bulk.add_to_set(principal, into, selected) do
      {:ok, result} ->
        done(socket, set_said(into, result, socket))

      {:error, reason} ->
        {:noreply, assign(socket, refused: set_refused(reason, socket.assigns.names))}
    end
  end

  def handle_event("verify", _params, socket) do
    count = length(socket.assigns.selected)
    _files = Bulk.verify(socket.assigns.selected)

    send(
      self(),
      {:selection,
       {:checking,
        "Checking the files of #{Words.number(count)} #{holdings(count)} against what was " <>
          "recorded when they arrived. Each row's state changes when its check finishes."}}
    )

    {:noreply, closed(socket)}
  end

  # What was done, said to the surface with the change kept, where it can be undone: naming
  # a maker and setting a date replace what the household said before, and the surface
  # offers to put that back.
  defp done(socket, said, change \\ nil) do
    send(self(), {:selection, {:done, said, change}})
    {:noreply, closed(socket)}
  end

  defp closed(socket),
    do: assign(socket, acting: nil, refused: nil, chosen: nil, find: "", found: [])

  defp panel!("maker"), do: :maker
  defp panel!("date"), do: :date
  defp panel!("set"), do: :set

  defp offered_set!(socket, id) do
    Enum.find(socket.assigns.sets, &(&1.id == id)) ||
      raise ArgumentError, "#{id} is not a set offered"
  end

  defp set_said({:new, name}, _result, _socket),
    do: "Made the set #{Words.isolated(String.trim(name))} and put these in it."

  defp set_said({:set, id}, %{added: added, already: already}, socket) do
    name = offered_set!(socket, id).name
    added_said = "Added #{Words.number(length(added))} to #{Words.isolated(name)}."

    case already do
      [] ->
        added_said

      [_one] ->
        added_said <> " One was in it already and keeps its place."

      several ->
        added_said <>
          " #{Words.capitalized(Words.number(length(several)))} were in it already and keep their places."
    end
  end

  defp set_refused(:unnamed, _names), do: "A set has to be called something."

  defp set_refused({:several_versions, work}, names),
    do:
      "#{Words.isolated(Map.fetch!(names, work))} has more than one version, so which of them belongs in a set is not said."

  defp proposal_refused({:holds_nothing, work}, names),
    do:
      "#{Words.isolated(Map.fetch!(names, work))} is held as no file, so there is nothing to say it is the same as."

  defp proposal_refused({:several_editions, work}, names),
    do:
      "#{Words.isolated(Map.fetch!(names, work))} is held as more than one edition. Open it to say which is the same."

  defp proposal_refused({:already_decided, :distinct}, _names),
    do: "These two were decided not to be the same."

  defp proposal_refused({:already_decided, _level}, _names),
    do: "These two were decided to be one already."

  defp holdings(1), do: "holding"
  defp holdings(_many), do: "holdings"

  @impl Phoenix.LiveComponent
  def render(assigns) do
    assigns = assign(assigns, :count, length(assigns.selected))

    ~H"""
    <section
      id={@id}
      aria-label="What to do with the selected"
      class="flex flex-col gap-2 max-md:sticky max-md:bottom-2 max-md:order-last max-md:z-10"
    >
      <div class={[
        "flex flex-col gap-2 rounded-md bg-fill-subtle p-2 md:flex-row md:flex-wrap md:items-center md:gap-3 md:px-4",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}>
        <div class="flex items-center gap-3">
          <span id="selection-count" class="grow text-body-md text-on-surface-strong md:grow-0">
            {@count} selected
          </span>
          <span aria-hidden="true" class="hidden h-6 w-px bg-border-subtle md:block"></span>
          <.button
            type="button"
            id="selection-clear-narrow"
            phx-click="clear"
            variant="bare"
            class="md:hidden"
          >
            Clear
          </.button>
        </div>

        <div class="grid grid-cols-2 gap-2 md:flex md:flex-wrap md:gap-3">
          <.button
            :if={@count == 2}
            type="button"
            id="selection-same"
            phx-click="same"
            phx-target={@myself}
            variant="subtle"
          >
            <.icon name="hero-square-2-stack" /> The same thing…
          </.button>
          <.button
            type="button"
            id="selection-maker"
            phx-click="open"
            phx-value-panel="maker"
            phx-target={@myself}
            disabled={match?({:refused, _}, @maker)}
            aria-expanded={to_string(@acting == :maker)}
            aria-controls="selection-maker-panel"
            aria-describedby={match?({:refused, _}, @maker) && "selection-maker-why"}
            variant="subtle"
            class={open_class()}
          >
            <.icon name="hero-user" /> {maker_action(@maker)}
          </.button>
          <.button
            type="button"
            id="selection-date"
            phx-click="open"
            phx-value-panel="date"
            phx-target={@myself}
            aria-expanded={to_string(@acting == :date)}
            aria-controls="selection-date-panel"
            variant="subtle"
            class={open_class()}
          >
            <.icon name="hero-clock" /> Set a date
          </.button>
          <.button
            type="button"
            id="selection-set"
            phx-click="open"
            phx-value-panel="set"
            phx-target={@myself}
            aria-expanded={to_string(@acting == :set)}
            aria-controls="selection-set-panel"
            variant="subtle"
            class={open_class()}
          >
            <.icon name="hero-rectangle-stack" /> Add to a set
          </.button>
          <.button
            type="button"
            id="selection-verify"
            phx-click="verify"
            phx-target={@myself}
            variant="subtle"
            class={@count == 2 && "max-md:col-span-2"}
          >
            <.icon name="hero-shield-check" /> Verify now
          </.button>
        </div>

        <div class="flex items-center gap-3 md:ms-auto">
          <span class="text-body-sm text-on-surface-muted md:max-w-[14rem]">
            Each correction is recorded against {recorded(@principal_name)}
          </span>
          <.button
            type="button"
            id="selection-clear"
            phx-click="clear"
            variant="bare"
            class="max-md:hidden"
          >
            Clear
          </.button>
        </div>
      </div>

      <p
        :if={match?({:refused, _}, @maker)}
        id="selection-maker-why"
        class="text-body-sm text-on-surface-muted"
      >
        {maker_why(@maker)}
      </p>

      <.maker_panel :if={@acting == :maker} {assigns} />
      <.date_panel :if={@acting == :date} {assigns} />
      <.set_panel :if={@acting == :set} {assigns} />
    </section>
    """
  end

  # A panel's button stays a subtle one, and while its panel is open takes the engaged
  # ground and the strong edge, as a pressed choice does.
  defp open_class,
    do: "aria-expanded:bg-fill-subtle-strong aria-expanded:border-border-strong"

  defp panel_class do
    [
      "flex flex-col gap-4 rounded-md bg-fill-subtle px-4 py-5 md:px-6",
      "border-[length:var(--sys-border-width-component)] border-border-strong"
    ]
  end

  defp maker_action({:ok, %{action: action}}), do: action
  defp maker_action({:refused, _why}), do: "Name who made them"

  defp maker_why({:refused, :several_kinds}),
    do: "These are of more than one kind, so who made them is named one kind at a time."

  defp maker_why({:refused, :unkinded}),
    do: "Nothing says what kind of thing these are, so there is no maker to name."

  defp maker_why({:refused, {:no_maker, category}}),
    do: "#{Surfaces.category_icon(category).name} are not credited to a maker here."

  defp asked(%{asked_one: one}, 1), do: one

  defp asked(%{asked_many: many}, count),
    do: String.replace(many, "{count}", Integer.to_string(count))

  defp committed(%{commit: commit}, count),
    do: String.replace(commit, "{count}", Integer.to_string(count))

  # Each already named, said once with how many of the selection it is on.
  defp already(named) do
    named
    |> Map.values()
    |> List.flatten()
    |> Enum.frequencies()
    |> Enum.sort_by(fn {name, times} -> {-times, name} end)
    |> Enum.map(fn {name, _times} -> name end)
  end

  defp maker_panel(assigns) do
    {:ok, words} = assigns.maker
    term = String.trim(assigns.find)

    offers =
      Enum.map(assigns.found, &%{id: &1.id, name: &1.name, said: holdings_said(&1.holdings)}) ++
        if(
          term != "" and
            not Enum.any?(assigns.found, &(String.downcase(&1.name) == String.downcase(term))),
          do: [%{id: nil, name: term, said: "Nobody here is known by that name yet"}],
          else: []
        )

    assigns =
      assign(assigns,
        words: words,
        term: term,
        offers: offers,
        already: already(assigns.named),
        named_on: map_size(assigns.named)
      )

    ~H"""
    <form
      id="selection-maker-panel"
      phx-change="maker-find"
      phx-submit="maker-name"
      phx-target={@myself}
      aria-labelledby="selection-maker-heading"
      class={panel_class()}
    >
      <h2 id="selection-maker-heading" class="text-title-md font-medium text-on-surface-strong">
        <label for="selection-maker-find">{asked(@words, @count)}</label>
      </h2>

      <button
        :if={@chosen}
        type="button"
        id="selection-maker-chosen"
        phx-click="maker-unpick"
        phx-target={@myself}
        aria-label={"Take #{Words.isolated(@chosen.name)} off"}
        class={[
          "flex min-h-target-touch items-center gap-2 self-start rounded-sm py-0 ps-4 pe-3",
          "bg-fill-subtle hover:bg-fill-subtle-strong text-body-sm text-on-surface-strong",
          "border-[length:var(--sys-border-width-component)]",
          "border-border-component hover:border-border-component-strong"
        ]}
      >
        <span dir="auto">{@chosen.name}</span> <.icon name="hero-x-mark-micro" />
      </button>

      <div
        :if={!@chosen}
        phx-hook="Finder"
        id="selection-maker-finder"
        class="flex max-w-[30rem] flex-col gap-2"
      >
        <input
          id="selection-maker-find"
          type="text"
          name="find"
          value={@find}
          data-found={@term}
          aria-describedby={
            Enum.join(
              ["selection-maker-found"] ++
                if(@already != [], do: ["selection-maker-already"], else: []),
              " "
            )
          }
          autocomplete="off"
          phx-debounce="200"
          dir="auto"
          class={[
            "min-h-target-touch rounded-md bg-fill-subtle px-3 text-body-md text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)] border-border-strong"
          ]}
        />
        <span id="selection-maker-found" class="text-caption text-on-surface-muted">
          <span data-found-words>{found_words(@term, @found, @offers)}</span>
          <span data-looking hidden>Looking for who is known by that…</span>
        </span>
        <ul
          :if={@offers != []}
          data-offers
          aria-label="People found"
          class={[
            "flex flex-col gap-0.5 rounded-md bg-surface-overlay p-1",
            "border-[length:var(--sys-border-width-component)] border-border-strong",
            "aria-busy:opacity-60"
          ]}
        >
          <li :for={{offer, index} <- Enum.with_index(@offers)}>
            <button
              type="button"
              id={"selection-maker-offer-#{offer.id || "new-#{index}"}"}
              data-offer
              phx-click="maker-pick"
              phx-target={@myself}
              phx-value-id={offer.id || ""}
              phx-value-name={offer.name}
              class="flex min-h-target-touch w-full flex-col justify-center gap-0.5 rounded-sm px-3 py-1 text-start hover:bg-fill-subtle-strong"
            >
              <span dir="auto" class="text-body-md text-on-surface-strong">
                {if offer.id,
                  do: offer.name,
                  else: "Add ‘#{Words.isolated(offer.name)}’ as someone new"}
              </span>
              <span class="text-caption text-on-surface-muted">{offer.said}</span>
            </button>
          </li>
        </ul>
      </div>

      <p :if={@already != []} id="selection-maker-already" class="text-body-sm text-on-surface-muted">
        Already named on {@named_on} of them: {names_said(@already)}. {@words.replaces}
      </p>

      <p
        :if={@refused}
        id="selection-maker-refused"
        role="status"
        class="text-body-sm text-status-error"
      >
        {@refused}
      </p>

      <div class="flex flex-wrap items-center gap-3">
        <.button type="submit" id="selection-maker-commit" variant="strong" disabled={is_nil(@chosen)}>
          {committed(@words, @count)}
        </.button>
        <.button type="button" phx-click="cancel" phx-target={@myself} variant="bare">Cancel</.button>
        <span class="text-body-sm text-on-surface-muted">
          Each is recorded against {recorded(@principal_name)}.
        </span>
      </div>
    </form>
    """
  end

  defp holdings_said(1), do: "1 holding"
  defp holdings_said(count), do: "#{count} holdings"

  # A count of the people found, which the offer to add someone new is not one of: it is
  # said after them, as the last thing the down arrow reaches.
  defp found_words("", _found, _offers), do: "Type a name to find who is known by it."

  defp found_words(_term, [], [_new]),
    do: "Nobody here is known by that name. The down arrow reaches adding them as someone new."

  defp found_words(_term, found, offers) when length(offers) > length(found),
    do:
      "#{found_count(found)} The down arrow reaches them, and then adding the name as someone new."

  defp found_words(_term, found, offers) when length(offers) == length(found),
    do: "#{found_count(found)} The down arrow reaches them."

  defp found_count(found), do: "#{Words.capitalized(Words.number(length(found)))} found."

  defp names_said(names), do: names |> Enum.map(&Words.isolated/1) |> Words.listed()

  defp recorded(nil), do: "a principal with no person of its own"
  defp recorded(name), do: Words.isolated(name)

  defp date_panel(assigns) do
    # A date is stated year first, so the stated forms sort into the order they fall in.
    assigns =
      assign(
        assigns,
        :dated,
        assigns.dates |> Map.values() |> Enum.uniq() |> Enum.sort() |> Enum.map(&Words.date/1)
      )

    ~H"""
    <form
      id="selection-date-panel"
      phx-change="date-change"
      phx-submit="date-set"
      phx-target={@myself}
      aria-labelledby="selection-date-heading"
      class={panel_class()}
    >
      <h2 id="selection-date-heading" class="text-title-md font-medium text-on-surface-strong">
        <label for="selection-date-field">
          {if @count == 1, do: "When was this made?", else: "When were these #{@count} made?"}
        </label>
      </h2>
      <div class="flex max-w-[30rem] flex-col gap-1">
        <input
          id="selection-date-field"
          type="text"
          name="date"
          value={@date}
          autocomplete="off"
          aria-describedby={
            Enum.join(
              ["selection-date-form"] ++
                if(@dates != %{}, do: ["selection-date-already"], else: []),
              " "
            )
          }
          class={[
            "min-h-target-touch rounded-md bg-fill-subtle px-3 text-body-md text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)]",
            if(@refused, do: "border-status-error", else: "border-border-strong")
          ]}
        />
        <span id="selection-date-form" class="text-caption text-on-surface-muted">
          A year, a month or a day, such as 1943-03-14
        </span>
      </div>

      <p :if={@dates != %{}} id="selection-date-already" class="text-body-sm text-on-surface-muted">
        {dated_said(map_size(@dates), @count)}: {Words.listed(@dated)}. Setting one replaces what was said of each, and leaves what their files say beside it.
      </p>

      <p
        :if={@refused}
        id="selection-date-refused"
        role="status"
        class="text-body-sm text-status-error"
      >
        {@refused}
      </p>

      <div class="flex flex-wrap items-center gap-3">
        <.button type="submit" id="selection-date-commit" variant="strong">
          Set the date on {@count}
        </.button>
        <.button type="button" phx-click="cancel" phx-target={@myself} variant="bare">Cancel</.button>
        <span class="text-body-sm text-on-surface-muted">
          Recorded against {recorded(@principal_name)}.
        </span>
      </div>
    </form>
    """
  end

  defp dated_said(dated, dated) when dated > 1, do: "All #{dated} have a date already"
  defp dated_said(1, 1), do: "It has a date already"
  defp dated_said(1, _count), do: "One of them has a date already"

  defp dated_said(dated, _count),
    do: "#{Words.capitalized(Words.number(dated))} of them have a date already"

  defp set_panel(assigns) do
    ~H"""
    <form
      id="selection-set-panel"
      phx-change="set-change"
      phx-submit="set-add"
      phx-target={@myself}
      aria-labelledby="selection-set-heading"
      class={panel_class()}
    >
      <h2 id="selection-set-heading" class="text-title-md font-medium text-on-surface-strong">
        Which set?
      </h2>
      <fieldset aria-labelledby="selection-set-heading" class="flex min-w-0 flex-col gap-1">
        <.choice
          :for={set <- @sets}
          id={"selection-set-#{set.id}"}
          name="set"
          value={set.id}
          checked={@set == set.id}
          label={set.name}
          said={in_set(set, @selected, @names)}
        />
        <.choice
          id="selection-set-new"
          name="set"
          value="new"
          checked={@set == "new"}
          label="A new set"
        >
          <div class="flex max-w-[30rem] flex-col gap-1">
            <label for="selection-set-name" class="text-body-sm text-on-surface-muted">
              Its name
            </label>
            <input
              id="selection-set-name"
              type="text"
              name="name"
              value={@set_name}
              autocomplete="off"
              dir="auto"
              class={[
                "min-h-target-touch rounded-md bg-fill-subtle px-3 text-body-md text-on-surface-strong",
                "border-[length:var(--sys-border-width-component)] border-border-strong"
              ]}
            />
          </div>
        </.choice>
      </fieldset>

      <p
        :if={@refused}
        id="selection-set-refused"
        role="status"
        class="text-body-sm text-status-error"
      >
        {@refused}
      </p>

      <div class="flex flex-wrap items-center gap-3">
        <.button type="submit" id="selection-set-commit" variant="strong" disabled={is_nil(@set)}>
          {set_commit(@set, @sets, @selected)}
        </.button>
        <.button type="button" phx-click="cancel" phx-target={@myself} variant="bare">Cancel</.button>
        <span class="text-body-sm text-on-surface-muted">
          Recorded against {recorded(@principal_name)}.
        </span>
      </div>
    </form>
    """
  end

  # How many are in the set now, and what happens to the selection in it: one already in it
  # keeps its place, and the rest go at the end in the order they are listed. Where only
  # some of the selection is in it, those are named, in the order the set keeps them,
  # since "some of these" leaves a person to find out which.
  defp in_set(set, selected, names) do
    held = Enum.filter(set.members, &(&1 in selected))
    now = "#{length(set.members)} in it now"

    case {held, length(selected) - length(held)} do
      {[], _going} ->
        "#{now}; these go at the end, in the order they are listed"

      {_held, 0} ->
        "#{now}, these among them"

      {held, 1} ->
        "#{now}, #{named(held, names)} among them; the other one goes at the end"

      {held, going} ->
        "#{now}, #{named(held, names)} among them; the other #{Words.number(going)} go at the end, in the order they are listed"
    end
  end

  defp named(works, names),
    do: works |> Enum.map(&Words.isolated(Map.fetch!(names, &1))) |> Words.listed()

  defp set_commit(nil, _sets, selected), do: "Add #{length(selected)} to a set"
  defp set_commit("new", _sets, selected), do: "Make the set and add #{length(selected)}"

  defp set_commit(id, sets, selected) do
    set = Enum.find(sets, &(&1.id == id))
    "Add #{Enum.count(selected, &(&1 not in set.members))} to #{Words.isolated(set.name)}"
  end
end
