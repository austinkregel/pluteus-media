defmodule PluteusWeb.Surfaces.Correction do
  @moduledoc """
  What a holding's line says, corrected where it is shown ([spec-10] §15.1, §15.2), and
  where each value came from (§15.3).

  Two kinds of holding are corrected this way. A reading's name, who wrote it, who read
  it, who published it and when are each a field; a release's name, the label it was
  issued on and when. The household's values are recorded beside the tags' by
  `Pluteus.Listening.Corrections`, which outrank them and leave them in place, so each
  field can be put back.

  Nothing is written until Record these, and only what was changed is written then. The
  form's events are the surface's: `draft` as it is typed into, `draft-add` and
  `draft-remove` for a list of agents, `record-correction`, `leave-correction` and
  `put-back`.
  """

  use PluteusWeb, :html

  alias Pluteus.Listening.Corrections
  alias PluteusWeb.Words

  @typedoc "What is being corrected: a reading, or a release of music."
  @type kind :: :reading | :release

  @agents [:author, :narrator, :issuer]

  @doc """
  The fields a kind of holding is corrected in, in the order its line says them.
  """
  @spec fields(kind()) :: [Corrections.field()]
  def fields(:reading), do: Corrections.fields()
  def fields(:release), do: [:name, :issuer, :issued]

  @doc """
  Of those, the ones that are lists of agents, each found among who is known here.
  """
  @spec agent_fields(kind()) :: [Corrections.field()]
  def agent_fields(kind), do: Enum.filter(fields(kind), &(&1 in @agents))

  @doc """
  The field a form names by `key`. A key the kind's form does not draw is not something
  it offered, and raises.
  """
  @spec field!(kind(), String.t()) :: Corrections.field()
  def field!(kind, key) do
    case Enum.find(fields(kind), &(Atom.to_string(&1) == key)) do
      nil -> raise ArgumentError, "a #{kind}'s correction has no field #{inspect(key)}"
      field -> field
    end
  end

  @doc """
  The agent field a form names by `key`, raising as `field!/2` does.
  """
  @spec agent_field!(kind(), String.t()) :: Corrections.field()
  def agent_field!(kind, key) do
    field = field!(kind, key)

    unless field in @agents,
      do: raise(ArgumentError, "#{key} of a #{kind} is not a list of agents")

    field
  end

  # §15.2's second tier: each value the line shows, a field in place.
  attr :kind, :atom, required: true, values: [:reading, :release]
  attr :id, :string, required: true, doc: "what every element of the form is named from"
  attr :draft, :map, required: true
  attr :corrected, :map, required: true
  attr :files, :integer, required: true, doc: "how many files the tags were read from"

  def correcting(assigns) do
    ~H"""
    <.form
      for={%{}}
      id={"#{@id}-correcting"}
      phx-change="draft"
      phx-submit="record-correction"
      aria-labelledby={"#{@id}-correcting-heading"}
      class={[
        "mt-2 flex flex-col gap-5 rounded-md bg-surface-raised p-4",
        "border-[length:var(--sys-border-width-hairline)] border-border-component"
      ]}
    >
      <h2
        id={"#{@id}-correcting-heading"}
        class="text-title-sm font-medium text-on-surface-strong"
      >
        What this should say
      </h2>

      <div class="flex flex-col gap-1">
        <label for={"#{@id}-correct-name"} class="text-body-sm text-on-surface-muted">
          The name this should have
        </label>
        <input
          id={"#{@id}-correct-name"}
          type="text"
          name="name"
          value={@draft.name}
          aria-describedby={described(@id, :name, @draft, ["#{@id}-correct-name-from"])}
          aria-invalid={Map.has_key?(@draft.refused, :name) && "true"}
          phx-mounted={JS.focus()}
          dir="auto"
          class={field_class(:name, @draft)}
        />
        <.from
          kind={@kind}
          id={@id}
          field={:name}
          draft={@draft}
          corrected={@corrected}
          files={@files}
        />
        <.refused id={@id} field={:name} draft={@draft} />
      </div>

      <div class="grid gap-x-6 gap-y-5 sm:grid-cols-2">
        <.agents
          :for={field <- agent_fields(@kind)}
          kind={@kind}
          id={@id}
          field={field}
          draft={@draft}
          corrected={@corrected}
          files={@files}
        />

        <div class="flex flex-col gap-1">
          <label for={"#{@id}-correct-issued"} class="text-body-sm text-on-surface-muted">
            {issued_label(@kind)}
          </label>
          <input
            id={"#{@id}-correct-issued"}
            type="text"
            name="issued"
            value={@draft.issued}
            aria-describedby={
              described(@id, :issued, @draft, [
                "#{@id}-correct-issued-how",
                "#{@id}-correct-issued-from"
              ])
            }
            aria-invalid={Map.has_key?(@draft.refused, :issued) && "true"}
            class={field_class(:issued, @draft)}
          />
          <span id={"#{@id}-correct-issued-how"} class="text-caption text-on-surface-muted">
            A year, a month or a day, written 1987, 1987-06 or 1987-06-14
          </span>
          <.from
            kind={@kind}
            id={@id}
            field={:issued}
            draft={@draft}
            corrected={@corrected}
            files={@files}
          />
          <.refused id={@id} field={:issued} draft={@draft} />
        </div>
      </div>

      <div class="flex flex-wrap items-center gap-3">
        <.button type="submit" id={"#{@id}-record"} variant="strong">
          Record these
        </.button>
        <.button type="button" id={"#{@id}-leave"} phx-click="leave-correction" variant="bare">
          Leave it as it is
        </.button>
        <span class="text-body-sm text-on-surface-muted">
          What the {tags(@files)} say is kept beside whatever you record.
        </span>
      </div>
    </.form>
    """
  end

  # A list of agents: each one held a button taking it off, and a field finding someone
  # to add, with what it found as a list of buttons beneath it.
  #
  # Not WAI-ARIA's combobox, whose options are generic elements given a role: A.2.7
  # assigns forced colours from element semantics, so such an option gets no mapping and
  # the one that is active is shown by nothing. Each thing found is a native button
  # instead, reached by real focus — the down arrow from the field, the arrows between
  # them, Escape or typing back to the field — so the house focus ring marks the one Enter
  # takes, under every contrast and colour mode. The same four directions, confirm and back
  # are a remote's (§17.5): the down arrow past the last leaves the list for the control
  # after it, so nothing below is out of reach. A line beneath the field says how many were
  # found and how to reach them, and the shell's live region says it as it changes. While
  # what was typed has not been answered the list is inert and the line says it is looking,
  # so nothing found for earlier text is taken by any key. A name nobody here is known by is
  # added only by the button saying so, and Enter in the field never submits the form.
  attr :kind, :atom, required: true
  attr :id, :string, required: true
  attr :field, :atom, required: true
  attr :draft, :map, required: true
  attr :corrected, :map, required: true
  attr :files, :integer, required: true

  defp agents(assigns) do
    %{kind: kind, field: field} = assigns
    key = Atom.to_string(field)
    term = String.trim(assigns.draft.find[field])
    offers = offers(kind, field, term, assigns.draft.found[field])

    assigns =
      assign(assigns,
        key: key,
        term: term,
        held: assigns.draft.values[field],
        offers: offers,
        found_words: found_in_words(kind, field, term, offers),
        legend: legend(kind, field),
        adding: adding(kind, field)
      )

    ~H"""
    <fieldset
      id={"#{@id}-correct-#{@key}"}
      aria-describedby={described(@id, @field, @draft, ["#{@id}-correct-#{@key}-from"])}
      phx-hook="Finder"
      class="flex min-w-0 flex-col gap-2"
    >
      <legend class="mb-2 text-body-sm text-on-surface-muted">{@legend}</legend>

      <%!-- A.4.3: a value held in a field is a chip, at the small radius; the pill is a
            facet's. --%>
      <ul :if={@held != []} class="flex flex-wrap gap-2">
        <li :for={{agent, index} <- Enum.with_index(@held)}>
          <button
            type="button"
            id={"#{@id}-#{@key}-held-#{held_as(agent)}"}
            phx-click="draft-remove"
            phx-value-field={@key}
            phx-value-index={index}
            aria-label={"Take #{Words.isolated(agent.name)} off #{in_words(@kind, @field)}"}
            class={[
              "flex min-h-target-touch items-center gap-2 rounded-sm py-0 ps-4 pe-3",
              "bg-fill-subtle hover:bg-fill-subtle-strong text-body-sm text-on-surface-strong",
              "border-[length:var(--sys-border-width-component)]",
              "border-border-component hover:border-border-component-strong"
            ]}
          >
            <span dir="auto">{agent.name}</span> <.icon name="hero-x-mark-micro" />
          </button>
        </li>
      </ul>

      <label for={"#{@id}-find-#{@key}"} class="text-body-sm text-on-surface-muted">
        {@adding}
      </label>
      <input
        id={"#{@id}-find-#{@key}"}
        type="text"
        name={"find[#{@key}]"}
        value={@draft.find[@field]}
        data-found={@term}
        aria-describedby={"#{@id}-found-#{@key}"}
        autocomplete="off"
        phx-debounce="200"
        dir="auto"
        class={field_class(@field, @draft)}
      />
      <span id={"#{@id}-found-#{@key}"} class="text-caption text-on-surface-muted">
        <span data-found-words>{@found_words}</span>
        <span data-looking hidden>Looking for who is known by that…</span>
      </span>

      <%!-- A picker, so on the overlay surface at the overlay's radius (A.4.3), and A.6:
            its edge is what says where it ends, so it takes the strong border at a
            boundary's width rather than a separator's. --%>
      <ul
        :if={@offers != []}
        id={"#{@id}-offers-#{@key}"}
        data-offers
        aria-label={"Who to add: #{String.downcase(@legend)}"}
        class={[
          "flex flex-col gap-0.5 rounded-lg bg-surface-overlay p-1",
          "border-[length:var(--sys-border-width-component)] border-border-strong",
          "aria-busy:opacity-60"
        ]}
      >
        <li :for={offer <- @offers}>
          <button
            type="button"
            id={"#{@id}-offer-#{@key}-#{held_as(offer)}"}
            data-offer
            phx-click="draft-add"
            phx-value-field={@key}
            phx-value-id={offer.id}
            phx-value-name={!offer.id && offer.name}
            class={[
              "flex min-h-target-touch w-full flex-col justify-center gap-0.5 rounded-sm px-3 py-1",
              "text-start hover:bg-fill-subtle-strong"
            ]}
          >
            <span dir="auto" class="text-body-md text-on-surface-strong">
              {if offer.id, do: offer.name, else: new(@kind, @field, offer.name)}
            </span>
            <span class="text-caption text-on-surface-muted">{offer.said}</span>
          </button>
        </li>
      </ul>

      <.from
        kind={@kind}
        id={@id}
        field={@field}
        draft={@draft}
        corrected={@corrected}
        files={@files}
      />
      <.refused id={@id} field={@field} draft={@draft} />
    </fieldset>
    """
  end

  # §15.3 beneath each field: what changed in this draft, or that the household corrected
  # it and when — with the way back — or that it is as the tags state it, or that the tags
  # state nothing for it.
  attr :kind, :atom, required: true
  attr :id, :string, required: true
  attr :field, :atom, required: true
  attr :draft, :map, required: true
  attr :corrected, :map, required: true
  attr :files, :integer, required: true

  defp from(assigns) do
    assigns = assign(assigns, :key, Atom.to_string(assigns.field))

    ~H"""
    <span
      id={"#{@id}-correct-#{@key}-from"}
      class="flex flex-wrap items-center gap-x-3 gap-y-1 text-caption text-on-surface-muted"
    >
      {from_words(@kind, @field, @draft, @corrected, @files)}
      <.icon
        :if={unstated?(@field, @draft, @corrected)}
        name="state-unknown-micro"
        class="order-first"
      />
      <.button
        :if={unchanged?(@field, @draft) and Map.has_key?(@corrected, @field)}
        type="button"
        id={"#{@id}-put-back-#{@key}"}
        phx-click="put-back"
        phx-value-field={@key}
        variant="subtle"
      >
        {put_back(@kind, @field)}
      </.button>
    </span>
    """
  end

  attr :id, :string, required: true
  attr :field, :atom, required: true
  attr :draft, :map, required: true

  defp refused(assigns) do
    assigns = assign(assigns, :said, assigns.draft.refused[assigns.field])

    ~H"""
    <p
      :if={@said}
      id={"#{@id}-correct-#{@field}-refused"}
      class="flex items-center gap-2 text-body-sm text-on-surface-strong"
    >
      <.icon name="hero-exclamation-circle-mini" class="shrink-0 text-status-error" /> {@said}
    </p>
    """
  end

  # The house field (core_components.ex): its ground, its placeholder ink, and the strong
  # edge that is all that says where it is, taking the error colour while it is refused.
  defp field_class(field, draft) do
    [
      "min-h-target-touch rounded-md bg-fill-subtle px-3 text-body-md text-on-surface-strong",
      "placeholder:text-on-surface-muted border-[length:var(--sys-border-width-component)]",
      if(Map.has_key?(draft.refused, field),
        do: "border-status-error",
        else: "border-border-strong"
      )
    ]
  end

  # What describes a field, and why it was refused where it was: a refusal is read with
  # the field it belongs to, not only seen beside it.
  defp described(id, field, draft, ids) do
    if Map.has_key?(draft.refused, field),
      do: Enum.join(ids ++ ["#{id}-correct-#{field}-refused"], " "),
      else: Enum.join(ids, " ")
  end

  # A chip is known by whom it holds, so taking one off leaves the next with its own
  # identity rather than the one removed (§17.7): an agent by its identifier, and one the
  # household names for the first time by that name.
  defp held_as(%{id: id}) when is_binary(id), do: id

  defp held_as(%{id: nil, name: name}),
    do: "new-" <> (name |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]+/u, "-"))

  # A release's name is not only ever its tags': matching names a release too, so where
  # its name came from is not said here as theirs.
  defp from_words(kind, field, draft, corrected, files) do
    cond do
      not unchanged?(field, draft) ->
        changed(field, draft, corrected, files)

      Map.has_key?(corrected, field) ->
        "Corrected on #{Calendar.strftime(corrected[field], "%-d %B %Y")}"

      {kind, field} == {:release, :name} ->
        nil

      Map.has_key?(draft.several, field) ->
        "The #{tags(files)} state #{Words.number(length(draft.several[field]))}: " <>
          Words.listed(draft.several[field])

      unstated?(field, draft, corrected) ->
        unstated(field, files)

      field in [:author, :narrator] ->
        "As the #{tags(files)} state them"

      true ->
        "As the #{tags(files)} state it"
    end
  end

  defp unchanged?(field, draft), do: now(field, draft) == draft.was[field]

  defp unstated?(field, draft, corrected),
    do:
      unchanged?(field, draft) and not Map.has_key?(corrected, field) and
        not Map.has_key?(draft.several, field) and draft.was[field] in ["", []]

  defp now(:name, draft), do: String.trim(draft.name)
  defp now(:issued, draft), do: String.trim(draft.issued)
  defp now(field, draft) when field in @agents, do: draft.values[field]

  defp unstated(:issued, files), do: "The #{tags(files)} state none"
  defp unstated(field, files) when field in @agents, do: "The #{tags(files)} name nobody"

  # What a draft changed of a list, said as who was taken off and who was added; a name
  # or a date changed is said only to be changed.
  defp changed(field, draft, corrected, files) when field in @agents do
    was = Enum.map(draft.was[field], & &1.name)
    now = Enum.map(draft.values[field], & &1.name)

    [
      (was -- now)
      |> Enum.map(&Words.isolated/1)
      |> in_list()
      |> then(&(&1 && "#{&1} taken off")),
      (now -- was) |> Enum.map(&Words.isolated/1) |> in_list() |> then(&(&1 && "#{&1} added"))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("; ")
    |> then(&"Changed here: #{&1}.")
    |> Kernel.<>(stated_count(field, draft, corrected, files))
  end

  defp changed(field, _draft, _corrected, _files) when field in [:name, :issued],
    do: "Changed here."

  defp stated_count(field, draft, corrected, files) do
    if Map.has_key?(corrected, field),
      do: "",
      else: " The #{tags(files)} name #{in_figures(length(draft.was[field]))}."
  end

  defp put_back(:release, :name), do: "Put back the name it had"
  defp put_back(_kind, _field), do: "Put back what the tags say"

  @doc """
  What putting a field back is acknowledged with.
  """
  @spec put_back_said(kind(), Corrections.field()) :: String.t()
  def put_back_said(:release, :name), do: "Put back the name it had."
  def put_back_said(kind, field), do: "Put back what the tags say of #{in_words(kind, field)}."

  defp in_list([]), do: nil
  defp in_list(names), do: Words.listed(names)

  # A count of people a person reads in a sentence.
  defp in_figures(0), do: "nobody"
  defp in_figures(count), do: Words.number(count)

  defp legend(:reading, :author), do: "Written by"
  defp legend(:reading, :narrator), do: "Read by"
  defp legend(:reading, :issuer), do: "Published by"
  defp legend(:release, :issuer), do: "Label"

  defp issued_label(:reading), do: "When it was published"
  defp issued_label(:release), do: "When it was issued"

  # What an issuer is called: a reading is published, and a release issued on a label.
  defp issuer(:reading), do: "publisher"
  defp issuer(:release), do: "label"

  @doc """
  What a field finding someone offers for what was typed: each agent found, with how much
  it is credited on or issued here, and then — where nobody found is known by exactly
  that name — the name itself, to be added as someone new.
  """
  @spec offers(kind(), atom(), String.t(), [map()]) :: [map()]
  def offers(kind, field, term, found) do
    known =
      Enum.map(found, &%{id: &1.id, name: &1.name, said: holdings(kind, field, &1.holdings)})

    named? = Enum.any?(found, &(String.downcase(&1.name) == String.downcase(term)))

    if term != "" and not named?,
      do: known ++ [%{id: nil, name: term, said: "Nobody here is known by that name yet"}],
      else: known
  end

  @doc """
  What a field finding someone says it found: nothing until something is typed, then how
  many were found, whether the name can be added as someone new, and how to reach them —
  since a list appearing is not something a person who cannot see it learns of otherwise.
  """
  @spec found_in_words(kind(), atom(), String.t(), [map()]) :: String.t()
  def found_in_words(_kind, _field, "", _offers), do: ""

  def found_in_words(kind, field, _term, offers) do
    found(kind, field, Enum.count(offers, & &1.id), Enum.any?(offers, &is_nil(&1.id)))
  end

  defp found(kind, :issuer, 0, true),
    do:
      "No #{issuer(kind)} here is known by that name. The down arrow reaches adding it as " <>
        "one of its own."

  defp found(_kind, role, 0, true) when role in [:author, :narrator],
    do: "Nobody here is known by that name. The down arrow reaches adding them as someone new."

  defp found(_kind, _field, 1, false), do: "One found here. The down arrow reaches it."

  defp found(_kind, _field, count, false) when count > 1,
    do: "#{Words.capitalized(in_figures(count))} found here. The down arrow reaches them."

  defp found(kind, :issuer, count, true) when count > 0,
    do:
      "#{Words.capitalized(in_figures(count))} found here, then a way to add the name as a " <>
        "#{issuer(kind)} of its own. The down arrow reaches them."

  defp found(_kind, role, count, true) when role in [:author, :narrator] and count > 0,
    do:
      "#{Words.capitalized(in_figures(count))} found here, then a way to add the name as " <>
        "someone new. The down arrow reaches them."

  defp adding(:reading, :author), do: "Add someone who wrote it"
  defp adding(:reading, :narrator), do: "Add someone who read it"
  defp adding(:reading, :issuer), do: "Add who published it"
  defp adding(:release, :issuer), do: "Add the label it was issued on"

  defp new(kind, :issuer, name),
    do: "Add “#{Words.isolated(name)}” as a #{issuer(kind)} of its own"

  defp new(_kind, role, name) when role in [:author, :narrator],
    do: "Add “#{Words.isolated(name)}” as someone new"

  defp holdings(:reading, :issuer, 1), do: "Published 1 holding here"
  defp holdings(:reading, :issuer, count), do: "Published #{count} holdings here"
  defp holdings(:release, :issuer, 1), do: "Issued 1 holding here"
  defp holdings(:release, :issuer, count), do: "Issued #{count} holdings here"

  defp holdings(_kind, role, 1) when role in [:author, :narrator],
    do: "Credited on 1 holding here"

  defp holdings(_kind, role, count) when role in [:author, :narrator],
    do: "Credited on #{count} holdings here"

  defp tags(1), do: "file's tags"
  defp tags(_files), do: "files' tags"

  @doc """
  How a correction's fields are said to a person, in the order the line says them.
  """
  @spec fields_in_words(kind(), [Corrections.field()]) :: String.t()
  def fields_in_words(kind, fields) do
    fields |> Enum.map(&in_words(kind, &1)) |> in_list()
  end

  @doc """
  That the tags a holding was read from are kept beside what was recorded.
  """
  @spec tags_kept(non_neg_integer()) :: String.t()
  def tags_kept(files), do: "The #{tags(files)} are kept as they were."

  defp in_words(_kind, :name), do: "the name"
  defp in_words(_kind, :author), do: "who wrote it"
  defp in_words(_kind, :narrator), do: "who read it"
  defp in_words(:reading, :issuer), do: "who published it"
  defp in_words(:release, :issuer), do: "the label"
  defp in_words(_kind, :issued), do: "the date"

  @doc """
  §15.3 for the line as a whole: where what it shows came from, the household's fields
  first, then the tags', each naming only what the line shows. `shown` is the fields the
  line shows a value the tags gave; nil where it shows none and nothing is corrected.
  """
  @spec stated(
          kind(),
          %{Corrections.field() => DateTime.t()},
          [Corrections.field()],
          non_neg_integer()
        ) :: String.t() | nil
  def stated(_kind, corrected, [], _files) when corrected == %{}, do: nil

  def stated(kind, corrected, shown, files) when corrected == %{},
    do: Words.capitalized(theirs(kind, shown, files))

  def stated(kind, corrected, shown, files) do
    {ours, theirs} =
      kind
      |> fields()
      |> Enum.filter(&(Map.has_key?(corrected, &1) or &1 in shown))
      |> Enum.split_with(&Map.has_key?(corrected, &1))

    ours = "#{fields_in_words(kind, ours)} as corrected here#{when_corrected(corrected)}"

    case theirs do
      [] -> ours
      theirs -> "#{ours}; #{theirs(kind, theirs, files)}"
    end
    |> Words.capitalized()
  end

  defp theirs(kind, [_one] = fields, files),
    do: "#{fields_in_words(kind, fields)} as the #{tags(files)} state it"

  defp theirs(kind, fields, files),
    do: "#{fields_in_words(kind, fields)} as the #{tags(files)} state them"

  # The day the household corrected them, where it was one day.
  defp when_corrected(corrected) do
    case corrected |> Map.values() |> Enum.map(&DateTime.to_date/1) |> Enum.uniq() do
      [day] -> " on #{Calendar.strftime(day, "%-d %B %Y")}"
      _several -> ""
    end
  end
end
