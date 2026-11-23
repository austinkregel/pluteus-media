defmodule PluteusWeb.Surfaces.Listening do
  @moduledoc """
  The transport and its chapter list: the surface a reading and a podcast episode are
  presented on ([spec-10] §12.1).

  A reading is resumed rather than started, so the primary action is Resume and its name
  carries where it resumes from — the principal's own position (§13.3), with the device it
  was reported from beside it. From the beginning is the one alternative, because a
  reading has no other track to start on.

  Its bands in their order (§8.4): what it is, its name, who wrote and read it and when;
  what to do with it and what is known of its bytes; the cover beside both; what the
  bytes are held as and in, and where the chapters come from; then the chapters, each a
  range of the one reading, pressable to be taken there. What plays it is the chrome's own
  transport, which is why the reading outlives moving to another surface.

  A reading carried by several files is still one reading. The parts are where the bytes
  are and not divisions anybody made, so they are never listed as though they were
  chapters: §12.3's position runs over the whole, and the transport spans the parts.
  """

  use PluteusWeb, :html

  alias Pluteus.Listening.Corrections
  alias Pluteus.Listening.Facts
  alias Pluteus.Playback
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Absence
  alias PluteusWeb.Native
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Surfaces.Music

  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :playable, :any, required: true
  attr :chapters, :list, required: true
  attr :reading, :map, required: true
  attr :cover, :any, required: true
  attr :reserved, :any, required: true
  attr :correcting, :any, required: true, doc: "the correction being drafted, or nil"
  attr :recorded, :any, required: true, doc: "what the last correction recorded, or nil"
  attr :corrected, :map, required: true, doc: "each field the household corrected, and when"

  def surface(assigns) do
    assigns =
      assigns
      |> assign(:length_ms, length_ms(assigns.playable))
      |> assign(:length_absent, length_absent(assigns.playable))
      |> assign(:at, at(assigns.chapters, assigns.reading.stopped))

    ~H"""
    <div class="flex w-full flex-1 flex-col">
      <div class="mx-auto flex w-full max-w-5xl flex-1 flex-col gap-8 p-4 sm:p-6">
        <div class={[
          "grid gap-x-8 gap-y-3",
          "[grid-template-areas:'identity'_'medium'_'action'_'facts']",
          "sm:grid-cols-[12rem_minmax(0,1fr)]",
          "sm:[grid-template-areas:'medium_identity'_'medium_action'_'medium_facts']"
        ]}>
          <.identity
            name={@name}
            category={@category}
            chapters={@chapters}
            reading={@reading}
            length_ms={@length_ms}
            length_absent={@length_absent}
            correcting={@correcting}
            recorded={@recorded}
            corrected={@corrected}
          />
          <.action
            playable={@playable}
            reading={@reading}
            chapters={@chapters}
            at={@at}
            length_ms={@length_ms}
          />
          <.cover
            cover={@cover}
            name={@name}
            category={@category}
            reserved={@reserved}
            files={@reading.held_in.files}
          />
          <.facts reading={@reading} chapters={@chapters} />
        </div>

        <.chapters
          chapters={@chapters}
          at={@at}
          stopped={@reading.stopped}
          files={@reading.held_in.files}
        />
      </div>
    </div>
    """
  end

  # §8.4's band 1: what it is and how it is divided, its name, who wrote and who read it,
  # when it was issued and how long it runs, and where those came from — correctable where
  # they are shown (§15.1).
  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :chapters, :list, required: true
  attr :reading, :map, required: true
  attr :length_ms, :any, required: true
  attr :length_absent, :string, required: true
  attr :correcting, :any, required: true
  attr :recorded, :any, required: true
  attr :corrected, :map, required: true

  defp identity(assigns) do
    assigns =
      assign(assigns,
        mark: Surfaces.category_icon(assigns.category),
        line: line(assigns.reading, assigns.length_ms, assigns.length_absent),
        credits_absent:
          {:absent, :credits, "Credited to", Atom.to_string(assigns.reading.absent.credits)}
      )

    ~H"""
    <div class="flex min-w-0 flex-col gap-2 [grid-area:identity]">
      <span class="flex items-center gap-2 text-body-md text-on-surface-muted">
        <.icon name={@mark.glyph <> "-mini"} class="text-class-audio" />
        {@mark.one}{counted(@chapters)}
      </span>

      <h1 id="listening-name" class="text-title-lg font-medium text-on-surface-strong">{@name}</h1>

      <%!-- §5.3: what the line does not hold is said in its place, so a line naming no
            publisher reads as a source that stated none rather than as one that failed
            to render. --%>
      <p id="listening-said" class="text-body-md text-on-surface-muted">
        <.credited :if={@reading.credits != []} credits={@reading.credits} />
        <.absent :if={@reading.credits == []} id="listening-credits-absent" part={@credits_absent} />
        <span :for={part <- @line}>
          <span> · </span> <.said part={part} />
        </span>
      </p>

      <div class="flex flex-wrap items-center gap-x-4 gap-y-2">
        <%!-- §15.3: where what the line says came from — the files' tags, or the
              household, field by field. --%>
        <p id="listening-stated" class="text-body-sm text-on-surface-muted">
          {stated(@corrected, @reading)}
        </p>

        <button
          :if={!@correcting}
          type="button"
          id="listening-not-right"
          phx-click="correct"
          aria-label="Not right? Correct the name, the credits, the publisher or the date"
          class={[
            "min-h-target-touch shrink-0 rounded-md px-3 text-body-sm text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)] border-border-strong",
            "hover:bg-fill-subtle-strong"
          ]}
        >
          Not right?
        </button>
      </div>

      <.correcting
        :if={@correcting}
        draft={@correcting}
        corrected={@corrected}
        files={@reading.held_in.files}
      />

      <p
        :if={@recorded}
        id="listening-recorded"
        class="flex items-center gap-2 text-body-sm text-on-surface-strong"
      >
        <.icon name="hero-check-circle-micro" class="shrink-0" /> {@recorded}
      </p>
    </div>
    """
  end

  # §15.2's second tier: each value the line shows, a field in place. Nothing is written
  # until Record these, and only what was changed is written then.
  attr :draft, :map, required: true
  attr :corrected, :map, required: true
  attr :files, :integer, required: true

  defp correcting(assigns) do
    ~H"""
    <.form
      for={%{}}
      id="listening-correcting"
      phx-change="draft"
      phx-submit="record-correction"
      aria-labelledby="listening-correcting-heading"
      class={[
        "mt-2 flex flex-col gap-5 rounded-md bg-surface-raised p-4",
        "border-[length:var(--sys-border-width-hairline)] border-border-component"
      ]}
    >
      <h2
        id="listening-correcting-heading"
        class="text-title-sm font-medium text-on-surface-strong"
      >
        What this should say
      </h2>

      <div class="flex flex-col gap-1">
        <label for="listening-correct-name" class="text-body-sm text-on-surface-muted">
          The name this should have
        </label>
        <input
          id="listening-correct-name"
          type="text"
          name="name"
          value={@draft.name}
          aria-describedby={described(:name, @draft, ["listening-correct-name-from"])}
          aria-invalid={Map.has_key?(@draft.refused, :name) && "true"}
          phx-mounted={JS.focus()}
          class={field_class(:name, @draft)}
        />
        <.from field={:name} draft={@draft} corrected={@corrected} files={@files} />
        <.refused field={:name} draft={@draft} />
      </div>

      <div class="grid gap-x-6 gap-y-5 sm:grid-cols-2">
        <.agents field={:author} draft={@draft} corrected={@corrected} files={@files} />
        <.agents field={:narrator} draft={@draft} corrected={@corrected} files={@files} />
        <.agents field={:issuer} draft={@draft} corrected={@corrected} files={@files} />

        <div class="flex flex-col gap-1">
          <label for="listening-correct-issued" class="text-body-sm text-on-surface-muted">
            When it was published
          </label>
          <input
            id="listening-correct-issued"
            type="text"
            name="issued"
            value={@draft.issued}
            aria-describedby={
              described(:issued, @draft, [
                "listening-correct-issued-how",
                "listening-correct-issued-from"
              ])
            }
            aria-invalid={Map.has_key?(@draft.refused, :issued) && "true"}
            class={field_class(:issued, @draft)}
          />
          <span id="listening-correct-issued-how" class="text-caption text-on-surface-muted">
            A year, a month or a day, written 1987, 1987-06 or 1987-06-14
          </span>
          <.from field={:issued} draft={@draft} corrected={@corrected} files={@files} />
          <.refused field={:issued} draft={@draft} />
        </div>
      </div>

      <div class="flex flex-wrap items-center gap-3">
        <button
          type="submit"
          id="listening-record"
          class={[
            "min-h-target-touch rounded-md bg-fill-subtle px-4 text-body-md text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)] border-border-strong hover:bg-fill-subtle-strong"
          ]}
        >
          Record these
        </button>
        <button
          type="button"
          id="listening-leave"
          phx-click="leave-correction"
          class="min-h-target-touch rounded-md px-4 text-body-md text-on-surface-strong hover:bg-fill-subtle-strong"
        >
          Leave it as it is
        </button>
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
  attr :field, :atom, required: true
  attr :draft, :map, required: true
  attr :corrected, :map, required: true
  attr :files, :integer, required: true

  defp agents(assigns) do
    field = assigns.field
    key = Atom.to_string(field)
    term = String.trim(assigns.draft.find[field])
    offers = offers(field, term, assigns.draft.found[field])

    assigns =
      assign(assigns,
        key: key,
        term: term,
        held: assigns.draft.values[field],
        offers: offers,
        found_words: found_in_words(field, term, offers),
        legend: legend(field),
        adding: adding(field)
      )

    ~H"""
    <fieldset
      id={"listening-correct-#{@key}"}
      aria-describedby={described(@field, @draft, ["listening-correct-#{@key}-from"])}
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
            id={"listening-#{@key}-held-#{held_as(agent)}"}
            phx-click="draft-remove"
            phx-value-field={@key}
            phx-value-index={index}
            aria-label={"Take #{agent.name} off #{in_words(@field)}"}
            class={[
              "flex min-h-target-touch items-center gap-2 rounded-sm bg-fill-subtle py-0 pl-4 pr-3",
              "border-[length:var(--sys-border-width-component)] border-border-strong",
              "text-body-md text-on-surface-strong hover:bg-fill-subtle-strong"
            ]}
          >
            <span>{agent.name}</span> <.icon name="hero-x-mark-micro" />
          </button>
        </li>
      </ul>

      <label for={"listening-find-#{@key}"} class="text-body-sm text-on-surface-muted">
        {@adding}
      </label>
      <input
        id={"listening-find-#{@key}"}
        type="text"
        name={"find[#{@key}]"}
        value={@draft.find[@field]}
        data-found={@term}
        aria-describedby={"listening-found-#{@key}"}
        autocomplete="off"
        phx-debounce="200"
        class={field_class(@field, @draft)}
      />
      <span id={"listening-found-#{@key}"} class="text-caption text-on-surface-muted">
        <span data-found-words>{@found_words}</span>
        <span data-looking hidden>Looking for who is known by that…</span>
      </span>

      <%!-- A picker, so on the overlay surface at the overlay's radius (A.4.3), and A.6:
            its edge is what says where it ends, so it takes the strong border at a
            boundary's width rather than a separator's. --%>
      <ul
        :if={@offers != []}
        id={"listening-offers-#{@key}"}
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
            id={"listening-offer-#{@key}-#{held_as(offer)}"}
            data-offer
            phx-click="draft-add"
            phx-value-field={@key}
            phx-value-id={offer.id}
            phx-value-name={!offer.id && offer.name}
            class={[
              "flex min-h-target-touch w-full flex-col justify-center gap-0.5 rounded-sm px-3 py-1",
              "text-left hover:bg-fill-subtle-strong"
            ]}
          >
            <span class="text-body-md text-on-surface-strong">
              {if offer.id, do: offer.name, else: new(@field, offer.name)}
            </span>
            <span class="text-caption text-on-surface-muted">{offer.said}</span>
          </button>
        </li>
      </ul>

      <.from field={@field} draft={@draft} corrected={@corrected} files={@files} />
      <.refused field={@field} draft={@draft} />
    </fieldset>
    """
  end

  # §15.3 beneath each field: what changed in this draft, or that the household corrected
  # it and when — with the way back — or that it is as the tags state it, or that the tags
  # state nothing for it.
  attr :field, :atom, required: true
  attr :draft, :map, required: true
  attr :corrected, :map, required: true
  attr :files, :integer, required: true

  defp from(assigns) do
    assigns = assign(assigns, :key, Atom.to_string(assigns.field))

    ~H"""
    <span
      id={"listening-correct-#{@key}-from"}
      class="flex flex-wrap items-center gap-x-3 gap-y-1 text-caption text-on-surface-muted"
    >
      {from_words(@field, @draft, @corrected, @files)}
      <.icon
        :if={unstated?(@field, @draft, @corrected)}
        name="state-unknown-micro"
        class="order-first"
      />
      <button
        :if={unchanged?(@field, @draft) and Map.has_key?(@corrected, @field)}
        type="button"
        id={"listening-put-back-#{@key}"}
        phx-click="put-back"
        phx-value-field={@key}
        class={[
          "min-h-target-touch rounded-md px-3 text-body-sm text-on-surface-strong",
          "border-[length:var(--sys-border-width-component)] border-border-strong",
          "hover:bg-fill-subtle-strong"
        ]}
      >
        Put back what the tags say
      </button>
    </span>
    """
  end

  attr :field, :atom, required: true
  attr :draft, :map, required: true

  defp refused(assigns) do
    assigns = assign(assigns, :said, assigns.draft.refused[assigns.field])

    ~H"""
    <p
      :if={@said}
      id={"listening-correct-#{@field}-refused"}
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
  defp described(field, draft, ids) do
    if Map.has_key?(draft.refused, field),
      do: Enum.join(ids ++ ["listening-correct-#{field}-refused"], " "),
      else: Enum.join(ids, " ")
  end

  # A chip is known by whom it holds, so taking one off leaves the next with its own
  # identity rather than the one removed (§17.7): an agent by its identifier, and one the
  # household names for the first time by that name.
  defp held_as(%{id: id}) when is_binary(id), do: id

  defp held_as(%{id: nil, name: name}),
    do: "new-" <> (name |> String.downcase() |> String.replace(~r/[^\p{L}\p{N}]+/u, "-"))

  defp from_words(field, draft, corrected, files) do
    cond do
      not unchanged?(field, draft) ->
        changed(field, draft, corrected, files)

      Map.has_key?(corrected, field) ->
        "Corrected on #{Calendar.strftime(corrected[field], "%-d %B")}"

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
        draft.was[field] in ["", []]

  defp now(:name, draft), do: String.trim(draft.name)
  defp now(:issued, draft), do: String.trim(draft.issued)
  defp now(field, draft) when field in [:author, :narrator, :issuer], do: draft.values[field]

  defp unstated(:issued, files), do: "The #{tags(files)} state none"

  defp unstated(field, files) when field in [:author, :narrator, :issuer],
    do: "The #{tags(files)} name nobody"

  # What a draft changed of a list, said as who was taken off and who was added; a name
  # or a date changed is said only to be changed.
  defp changed(field, draft, corrected, files) when field in [:author, :narrator, :issuer] do
    was = Enum.map(draft.was[field], & &1.name)
    now = Enum.map(draft.values[field], & &1.name)

    [
      (was -- now) |> in_list() |> then(&(&1 && "#{&1} taken off")),
      (now -- was) |> in_list() |> then(&(&1 && "#{&1} added"))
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

  defp in_list([]), do: nil

  defp in_list(names) do
    names
    |> Enum.with_index()
    |> Enum.map_join(fn {name, at} -> joined(at, length(names)) <> name end)
  end

  # A count a person reads in a sentence, in words up to twelve.
  defp in_figures(0), do: "nobody"

  defp in_figures(count) when count in 1..12,
    do: Enum.at(~w(one two three four five six seven eight nine ten eleven twelve), count - 1)

  defp in_figures(count), do: Integer.to_string(count)

  defp legend(:author), do: "Written by"
  defp legend(:narrator), do: "Read by"
  defp legend(:issuer), do: "Published by"

  @doc """
  What a field finding someone offers for what was typed: each agent found, with how much
  it is credited on or published here, and then — where nobody found is known by exactly
  that name — the name itself, to be added as someone new.
  """
  @spec offers(atom(), String.t(), [map()]) :: [map()]
  def offers(field, term, found) do
    known = Enum.map(found, &%{id: &1.id, name: &1.name, said: holdings(field, &1.holdings)})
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
  @spec found_in_words(atom(), String.t(), [map()]) :: String.t()
  def found_in_words(_field, "", _offers), do: ""

  def found_in_words(field, _term, offers) do
    found(field, Enum.count(offers, & &1.id), Enum.any?(offers, &is_nil(&1.id)))
  end

  defp found(:issuer, 0, true),
    do:
      "No publisher here is known by that name. The down arrow reaches adding it as one of its own."

  defp found(role, 0, true) when role in [:author, :narrator],
    do: "Nobody here is known by that name. The down arrow reaches adding them as someone new."

  defp found(_field, 1, false), do: "One found here. The down arrow reaches it."

  defp found(_field, count, false) when count > 1,
    do: "#{capitalized(in_figures(count))} found here. The down arrow reaches them."

  defp found(:issuer, count, true) when count > 0,
    do:
      "#{capitalized(in_figures(count))} found here, then a way to add the name as a publisher " <>
        "of its own. The down arrow reaches them."

  defp found(role, count, true) when role in [:author, :narrator] and count > 0,
    do:
      "#{capitalized(in_figures(count))} found here, then a way to add the name as someone " <>
        "new. The down arrow reaches them."

  defp adding(:author), do: "Add someone who wrote it"
  defp adding(:narrator), do: "Add someone who read it"
  defp adding(:issuer), do: "Add who published it"

  defp new(:issuer, name), do: "Add “#{name}” as a publisher of its own"
  defp new(role, name) when role in [:author, :narrator], do: "Add “#{name}” as someone new"

  defp holdings(:issuer, 1), do: "Published 1 holding here"
  defp holdings(:issuer, count), do: "Published #{count} holdings here"
  defp holdings(role, 1) when role in [:author, :narrator], do: "Credited on 1 holding here"

  defp holdings(role, count) when role in [:author, :narrator],
    do: "Credited on #{count} holdings here"

  defp tags(1), do: "file's tags"
  defp tags(_files), do: "files' tags"

  @doc """
  How a correction's fields are said to a person, in the order the line says them.
  """
  @spec fields_in_words([atom()]) :: String.t()
  def fields_in_words(fields) do
    fields |> Enum.map(&in_words/1) |> in_list()
  end

  @doc """
  That the tags a reading was read from are kept beside what was recorded.
  """
  @spec tags_kept(map()) :: String.t()
  def tags_kept(reading), do: "The #{tags(reading.held_in.files)} are kept as they were."

  defp in_words(:name), do: "the name"
  defp in_words(:author), do: "who wrote it"
  defp in_words(:narrator), do: "who read it"
  defp in_words(:issuer), do: "who published it"
  defp in_words(:issued), do: "the date"

  # Who it credits, each a door to their own page. Where the people who wrote it are the
  # people who read it, they are named once.
  attr :credits, :list, required: true

  defp credited(assigns) do
    assigns =
      assign(
        assigns,
        :said,
        if(Facts.read_by_its_authors?(assigns.credits),
          do: [
            %{role: :author, words: "Written and read by", agents: authors(assigns.credits)}
          ],
          else:
            for(
              credit <- assigns.credits,
              do: %{role: credit.role, words: in_role(credit.role), agents: credit.agents}
            )
        )
      )

    # Written compactly and kept from the formatter: a line break between a name and the
    # comma after it is a space a person reads. A link is known by its role as well as its
    # agent, because one person may be credited in two (§17.7).
    ~H"""
    <span :for={{credit, index} <- Enum.with_index(@said)} phx-no-format><span :if={index > 0}> · </span>{credit.words <> " "}<span :for={{agent, at} <- Enum.with_index(credit.agents)}>{joined(at, length(credit.agents))}<.link id={"listening-credit-#{credit.role}-#{agent.id}"} navigate={"/#{Native.paths()[agent.kind]}/#{agent.id}"} class="text-on-surface-strong underline decoration-border-strong underline-offset-4">{agent.name}</.link></span></span>
    """
  end

  defp authors(credits), do: Enum.find(credits, &(&1.role == :author)).agents

  # Names in a list are said as a person says them: commas, and "and" before the last. The
  # first follows the role's words, which carry the space before it: a text node of a
  # space alone is one a document may drop.
  defp joined(0, _count), do: ""
  defp joined(at, count) when at == count - 1, do: " and "
  defp joined(_at, _count), do: ", "

  # §8.4's band 2: Resume from where the principal stopped, the beginning, the queue, and
  # what the household knows of the bytes (§16.2).
  attr :playable, :any, required: true
  attr :reading, :map, required: true
  attr :chapters, :list, required: true
  attr :at, :any, required: true
  attr :length_ms, :any, required: true

  defp action(%{playable: {:error, refusal}} = assigns) do
    assigns = assign(assigns, :why, Playback.why(refusal))

    ~H"""
    <div class="flex flex-col gap-2 [grid-area:action]">
      <p id="listening-refusal" class="text-body-sm text-on-surface-muted">{@why}</p>
    </div>
    """
  end

  defp action(assigns) do
    ~H"""
    <div class="flex flex-col gap-2 [grid-area:action]">
      <div class="flex flex-wrap items-center gap-3">
        <button
          type="button"
          id="listening-start"
          phx-click="play-entry"
          phx-value-index="0"
          aria-label={resume_label(@reading.stopped)}
          class={[
            "inline-flex min-h-target-touch items-center gap-2 rounded-md px-6",
            "bg-class-audio text-body-md text-on-class forced-color-adjust-none"
          ]}
        >
          <.icon name="hero-play-mini" /> {if @reading.stopped, do: "Resume", else: "Play"}
        </button>

        <button
          :if={@reading.stopped}
          type="button"
          id="listening-from-start"
          phx-click="from-start"
          class={[
            "inline-flex min-h-target-touch items-center rounded-md px-4",
            "border-[length:var(--sys-border-width-component)] border-border-strong",
            "text-body-md text-on-surface-strong hover:bg-fill-subtle-strong"
          ]}
        >
          From the beginning
        </button>

        <button
          type="button"
          id="listening-queue"
          phx-click="queue-release"
          class={[
            "inline-flex min-h-target-touch items-center gap-2 rounded-md px-4",
            "border-[length:var(--sys-border-width-component)] border-border-strong",
            "text-body-md text-on-surface-strong hover:bg-fill-subtle-strong"
          ]}
        >
          <.icon name="hero-plus-mini" /> Queue
        </button>

        <span class="grow"></span>

        <.standing :if={@reading.standing} standing={@reading.standing} />
      </div>

      <%!-- Written compactly and kept from the formatter: a line break beside the
            position is a space before the comma that follows it. --%>
      <p
        :if={@reading.stopped}
        id="listening-stopped"
        class="text-body-sm text-on-surface-muted"
        phx-no-format
      >You stopped at <span class="font-mono text-on-surface-strong">{Medium.clock(@reading.stopped.position_ms)}</span>{in_chapter(@chapters, @at)}, on {Calendar.strftime(@reading.stopped.at, "%-d %B")} {on(@reading.stopped.on)}<span :if={@length_ms}> · <span class="font-mono text-on-surface-strong">{Medium.clock(max(@length_ms - @reading.stopped.position_ms, 0))}</span> left</span></p>
    </div>
    """
  end

  defp resume_label(nil), do: "Play from the beginning"
  defp resume_label(%{position_ms: at}), do: "Resume from #{spoken(at)}"

  defp in_chapter(_chapters, nil), do: ""
  defp in_chapter(chapters, at), do: ", in chapter #{Enum.at(chapters, at).name}"

  defp on(:this), do: "on this browser"
  defp on(label), do: "on #{label}"

  # §16.3: not knowing is a third state and is never drawn as sound.
  attr :standing, :map, required: true

  defp standing(%{standing: %{state: :verified}} = assigns) do
    ~H"""
    <span id="listening-standing" class="flex items-center gap-3">
      <span class="inline-flex items-center gap-1 rounded-full bg-status-success px-3 py-1 text-body-sm text-on-status-success forced-color-adjust-none">
        <.icon name="hero-shield-check-micro" /> Verified
      </span>
      <span class="text-body-sm text-on-surface-muted">{Music.ago(@standing.at)}</span>
    </span>
    """
  end

  defp standing(%{standing: %{state: :unverified}} = assigns) do
    ~H"""
    <span
      id="listening-standing"
      class={[
        "inline-flex items-center gap-1 rounded-full px-3 py-1 text-body-sm text-on-surface-strong",
        "border-[length:var(--sys-border-width-hairline)] border-border-strong"
      ]}
    >
      <.icon name="integrity-overdue-micro" /> Unverified
    </span>
    """
  end

  defp standing(%{standing: %{state: state}} = assigns)
       when state in [:mismatched, :unreadable] do
    ~H"""
    <.link
      id="listening-standing"
      navigate={~p"/findings"}
      class="inline-flex min-h-target-touch items-center gap-1 rounded-full bg-status-error px-3 text-body-sm text-on-status-error forced-color-adjust-none"
    >
      <.icon name="hero-exclamation-circle-micro" /> Damaged
    </.link>
    """
  end

  # §8.4's band 3: the cover, or §5.3's words in the place it would have gone. A cover
  # taken from the picture the reading's own file carries says so beneath it, because
  # nobody chose it as the cover: it is whatever the file was published with.
  attr :cover, :any, required: true
  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :reserved, :any, required: true
  attr :files, :integer, required: true

  defp cover(%{cover: nil} = assigns) do
    assigns = assign(assigns, :mark, Surfaces.category_icon(assigns.category))

    ~H"""
    <div
      id="listening-cover"
      class={[
        "flex aspect-square w-48 flex-col items-center justify-center gap-3 rounded-md p-4 [grid-area:medium]",
        "border-[length:var(--sys-border-width-hairline)] border-border-strong bg-surface-raised"
      ]}
    >
      <.icon name={@mark.glyph} size={80} class="text-class-audio" />
      <span class="flex items-center gap-2 text-body-sm text-on-surface-muted">
        <.icon name="state-not-held" /> Cover art not held
      </span>
    </div>
    """
  end

  defp cover(%{cover: %{from: :file}} = assigns) do
    ~H"""
    <div class="flex w-48 flex-col gap-2 [grid-area:medium]">
      <img
        id="listening-cover"
        src={@cover.at}
        alt={"The cover of #{@name}, from the picture embedded in #{embedded_in(@files)}"}
        style={"aspect-ratio: #{@reserved}"}
        class={[
          "w-48 rounded-md object-cover",
          "border-[length:var(--sys-border-width-hairline)] border-border-subtle bg-surface-raised"
        ]}
      />
      <span id="listening-cover-from" class="text-caption text-on-surface-muted">
        Cover from the file's own picture
      </span>
    </div>
    """
  end

  defp cover(%{cover: %{from: :companion}} = assigns) do
    ~H"""
    <img
      id="listening-cover"
      src={@cover.at}
      alt={"The cover of #{@name}"}
      style={"aspect-ratio: #{@reserved}"}
      class={[
        "w-48 rounded-md object-cover [grid-area:medium]",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle bg-surface-raised"
      ]}
    />
    """
  end

  defp embedded_in(1), do: "the file"
  defp embedded_in(_several), do: "its files"

  # §8.4's band 4: what the bytes are held as, what they are held in, and where the
  # chapters come from — each a recorded fact or its state in words.
  attr :reading, :map, required: true
  attr :chapters, :list, required: true

  defp facts(assigns) do
    ~H"""
    <dl
      id="listening-facts"
      class={[
        "grid grid-cols-1 gap-px overflow-hidden rounded-md bg-border-subtle sm:grid-cols-3 [grid-area:facts]",
        "border-[length:var(--sys-border-width-hairline)] border-border-strong"
      ]}
    >
      <div class="flex flex-col gap-1 bg-surface-raised px-4 py-2">
        <dt class="text-body-sm text-on-surface-muted">Held as</dt>
        <dd
          :if={@reading.held_as != []}
          id="listening-held-as"
          class="text-body-md text-on-surface-strong"
        >
          {Enum.join(@reading.held_as, "; ")}
        </dd>
        <dd :if={@reading.held_as == []} id="listening-held-as" class="text-body-md">
          <Absence.statement state="not_yet_examined" />
        </dd>
      </div>
      <div class="flex flex-col gap-1 bg-surface-raised px-4 py-2">
        <dt class="text-body-sm text-on-surface-muted">Held in</dt>
        <dd id="listening-held-in" class="text-body-md text-on-surface-strong">
          {held_in(@reading.held_in)}
        </dd>
      </div>
      <div class="flex flex-col gap-1 bg-surface-raised px-4 py-2">
        <dt class="text-body-sm text-on-surface-muted">
          {if @chapters == [], do: "Chapters", else: "Chapters from"}
        </dt>
        <dd
          :if={@chapters != []}
          id="listening-chapters-from"
          class="text-body-md text-on-surface-strong"
        >
          {if @reading.held_in.files == 1,
            do: "The file's own chapter marks",
            else: "The files' own chapter marks"}
        </dd>
        <dd
          :if={@chapters == []}
          id="listening-chapters-from"
          class="flex items-center gap-2 text-body-md text-on-surface-muted"
        >
          <.icon name="state-unknown-micro" /> None stated
        </dd>
      </div>
    </dl>
    """
  end

  defp held_in(%{files: 0}), do: "No file"
  defp held_in(%{files: 1, format: format}), do: "One #{format} file"
  defp held_in(%{files: files}), do: "#{files} files, played as one"

  # §8.4's band 5: the chapters, each a range of the one reading — from where it starts to
  # where the next begins — pressable to be taken there. The one the principal stopped in
  # is marked, with how far into it they are.
  attr :chapters, :list, required: true
  attr :at, :any, required: true
  attr :stopped, :any, required: true
  attr :files, :integer, required: true

  defp chapters(%{chapters: []} = assigns) do
    ~H"""
    <p id="listening-chapters-absent" class="max-w-measure text-body-md text-on-surface-muted">
      {if @files > 1, do: "Its files state no chapters", else: "It states no chapters"}, so none are listed.
      <span :if={@files > 1}>
        The {@files} files are where the bytes are, not divisions anybody made: the position
        runs over the whole of it.
      </span>
    </p>
    """
  end

  defp chapters(assigns) do
    ~H"""
    <section aria-labelledby="listening-chapters-heading" class="flex flex-col">
      <div class={[
        "mb-2 flex flex-wrap items-center gap-3 pb-2",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}>
        <h2 id="listening-chapters-heading" class="text-title-md font-medium text-on-surface-strong">
          Chapters
        </h2>
        <span class="text-body-sm text-on-surface-muted">
          named as the file names them, each from where it starts to where the next begins
        </span>
      </div>

      <ol id="listening-chapters" class="flex flex-col">
        <li :for={{chapter, index} <- Enum.with_index(@chapters)}>
          <button
            type="button"
            phx-click="chapter"
            phx-value-index={index}
            aria-current={index == @at && "true"}
            class={[
              "flex min-h-target-touch w-full flex-col justify-center gap-1.5 rounded-sm pr-3 text-left",
              "hover:bg-fill-subtle-strong",
              if(index == @at,
                do: [
                  "pl-3 border-l-[length:var(--sys-border-width-component)] border-border-strong",
                  "bg-fill-subtle"
                ],
                else: "pl-[calc(var(--spacing)*3+var(--sys-border-width-component))]"
              )
            ]}
          >
            <span class="flex w-full items-center gap-3">
              <span class="grow truncate text-body-md text-on-surface-strong">{chapter.name}</span>
              <span class="w-44 shrink-0 font-mono text-caption text-on-surface-muted">
                {Medium.clock(chapter.start_ms)} – {Medium.clock(chapter.end_ms)}
              </span>
              <span class="w-16 shrink-0 text-right font-mono text-caption text-on-surface-muted">
                {Medium.clock(chapter.end_ms - chapter.start_ms)}
              </span>
            </span>
            <span
              :if={index == @at}
              aria-hidden="true"
              class="block h-0.5 w-full rounded-full bg-border-subtle"
            >
              <span
                class="block h-0.5 rounded-full bg-border-strong"
                style={"width: #{into(chapter, @stopped)}%"}
              >
              </span>
            </span>
          </button>
        </li>
      </ol>
    </section>
    """
  end

  @doc """
  How a credit's role is said to a person (§8.5).

  A clause each over `Pluteus.Catalog.Credit.roles/0` and no catch-all, so a role the
  catalog gains reaches a person in words rather than in the model's own vocabulary.
  """
  @spec in_role(atom()) :: String.t()
  def in_role(:author), do: "Written by"
  def in_role(:narrator), do: "Read by"
  def in_role(:artist), do: "By"
  def in_role(:album_artist), do: "By"

  defp counted([]), do: ""
  defp counted([_one]), do: " · 1 chapter"
  defp counted(chapters), do: " · #{length(chapters)} chapters"

  # Who published it, when it was issued and how long it runs: each as recorded, or its
  # absence in §5.2's words. A date's state is the record's (`Facts`): what a person
  # asserted, a failure, or the tags read and stating none. A publisher is no field an
  # assertion may be about (the registry's absence fields), so the tags stating none is all
  # there is to say. A length's is the playback refusal's: no file is *not held*, a part
  # nobody has measured *not yet examined*.
  defp line(reading, length_ms, length_absent) do
    [
      case reading.issuers do
        [] -> {:absent, :issuer, "Publisher", "unknown"}
        issuers -> {:held, :issuer, Enum.map_join(issuers, " / ", & &1.name)}
      end,
      case reading.issued do
        nil -> {:absent, :issued, "Date", Atom.to_string(reading.absent.issued)}
        issued -> {:held, :issued, issued}
      end,
      case length_ms do
        nil -> {:absent, :length, "Length", length_absent}
        length_ms -> {:held, :length, Medium.clock(length_ms)}
      end
    ]
  end

  attr :part, :any, required: true

  defp said(%{part: {:held, _field, text}} = assigns) do
    assigns = assign(assigns, :text, text)

    ~H"""
    <span>{@text}</span>
    """
  end

  defp said(%{part: {:absent, field, _label, _state}} = assigns) do
    assigns = assign(assigns, :id, "listening-#{field}-absent")

    ~H"""
    <.absent id={@id} part={@part} />
    """
  end

  # An absence in the line: the marker A.8.8 draws for its state, what is absent, and
  # the state in §5.2's words.
  attr :id, :string, required: true
  attr :part, :any, required: true

  defp absent(%{part: {:absent, _field, label, state}} = assigns) do
    assigns = assign(assigns, label: label, state: state, glyph: absence_glyph(state))

    ~H"""
    <span id={@id} class="inline-flex items-center gap-1">
      <.icon name={@glyph} class="shrink-0" />{@label}: <Absence.statement state={@state} />
    </span>
    """
  end

  defp absence_glyph("not_held"), do: "state-not-held-micro"
  defp absence_glyph("not_yet_examined"), do: "state-not-yet-examined-micro"
  defp absence_glyph("attempted_failed"), do: "state-attempted-failed-micro"
  defp absence_glyph("unknown"), do: "state-unknown-micro"
  defp absence_glyph("sought_not_found"), do: "state-sought-not-found-micro"
  defp absence_glyph("known_unknowable"), do: "state-known-unknowable-micro"
  defp absence_glyph("known_absent"), do: "state-known-absent-micro"

  # Why a reading has no length to state, one clause per refusal `Playback` gives: no file
  # is *not held*; bytes not yet normalized, or a part no probe has measured, are *not yet
  # examined*. Only read where no length was had.
  defp length_absent({:error, {:holds_no_file, _manifestation}}), do: "not_held"
  defp length_absent({:error, {:not_normalized, _manifestation}}), do: "not_yet_examined"
  defp length_absent({:error, {:sequence_unmeasured, _manifestation}}), do: "not_yet_examined"
  defp length_absent({:ok, _playable}), do: "not_yet_examined"

  # The household's fields first, then the tags', each naming only what the line shows: a
  # credit or a date the tags state none of is not said to be as the tags state it.
  defp stated(corrected, reading) when corrected == %{} do
    said =
      [
        "names",
        Enum.any?(reading.credits) && "credits",
        reading.issued != nil && "date"
      ]
      |> Enum.filter(& &1)
      |> in_list()

    capitalized("#{said} as the #{tags(reading.held_in.files)} state them")
  end

  defp stated(corrected, reading) do
    {ours, theirs} =
      Corrections.fields()
      |> Enum.filter(&(Map.has_key?(corrected, &1) or shown?(&1, reading)))
      |> Enum.split_with(&Map.has_key?(corrected, &1))

    ours = "#{fields_in_words(ours)} as corrected here#{when_corrected(corrected)}"

    case theirs do
      [] ->
        ours

      theirs ->
        "#{ours}; #{fields_in_words(theirs)} as the #{tags(reading.held_in.files)} state them"
    end
    |> capitalized()
  end

  defp shown?(:name, _reading), do: true
  defp shown?(:issuer, reading), do: reading.issuers != []
  defp shown?(:issued, reading), do: reading.issued != nil

  defp shown?(role, reading) when role in [:author, :narrator],
    do: Enum.any?(reading.credits, &(&1.role == role))

  # The day the household corrected them, where it was one day.
  defp when_corrected(corrected) do
    case corrected |> Map.values() |> Enum.map(&DateTime.to_date/1) |> Enum.uniq() do
      [day] -> " on #{Calendar.strftime(day, "%-d %B")}"
      _several -> ""
    end
  end

  defp capitalized(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

  # The chapter the principal stopped in, where they stopped somewhere and the reading is
  # divided.
  defp at(_chapters, nil), do: nil
  defp at([], _stopped), do: nil

  defp at(chapters, %{position_ms: position}) do
    chapters
    |> Enum.with_index()
    |> Enum.filter(fn {chapter, _index} -> chapter.start_ms <= position end)
    |> List.last({nil, 0})
    |> elem(1)
  end

  # How far into its chapter the stopping place is, as a share of the chapter.
  defp into(%{start_ms: start, end_ms: finish}, %{position_ms: position}) when finish > start,
    do: Float.round(min(max(position - start, 0) / (finish - start), 1.0) * 100, 1)

  defp into(_chapter, _stopped), do: 0

  defp length_ms({:error, _refusal}), do: nil
  defp length_ms({:ok, %{to_ms: to, from_ms: from}}) when is_integer(to), do: to - from

  defp length_ms({:ok, %{parts: parts}}) do
    durations = Enum.map(parts, & &1.duration_ms)

    if Enum.any?(durations, &is_nil/1), do: nil, else: Enum.sum(durations)
  end

  defp spoken(milliseconds) do
    total = div(milliseconds, 1000)
    {hours, minutes, seconds} = {div(total, 3600), div(rem(total, 3600), 60), rem(total, 60)}

    [{hours, "hour"}, {minutes, "minute"}, {seconds, "second"}]
    |> Enum.reject(fn {figure, _unit} -> figure == 0 end)
    |> case do
      [] ->
        "0 seconds"

      parts ->
        Enum.map_join(parts, " ", fn {figure, unit} -> "#{figure} #{plural(figure, unit)}" end)
    end
  end

  defp plural(1, unit), do: unit
  defp plural(_many, unit), do: unit <> "s"
end
