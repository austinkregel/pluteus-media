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
  attr :naming, :boolean, required: true
  attr :named, :any, required: true

  def surface(assigns) do
    assigns =
      assigns
      |> assign(:length_ms, length_ms(assigns.playable))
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
            naming={@naming}
            named={@named}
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
  attr :naming, :boolean, required: true
  attr :named, :any, required: true

  defp identity(assigns) do
    assigns =
      assign(assigns,
        mark: Surfaces.category_icon(assigns.category),
        line: line(assigns.reading, assigns.length_ms)
      )

    ~H"""
    <div class="flex min-w-0 flex-col gap-2 [grid-area:identity]">
      <span class="flex items-center gap-2 text-body-md text-on-surface-muted">
        <.icon name={@mark.glyph <> "-mini"} class="text-class-audio" />
        {@mark.name}{counted(@chapters)}
      </span>

      <h1 id="listening-name" class="text-title-lg font-medium text-on-surface-strong">{@name}</h1>

      <p
        :if={@reading.credits != [] or @line != []}
        id="listening-said"
        class="text-body-md text-on-surface-muted"
      >
        <.credited credits={@reading.credits} />
        <span :for={{part, index} <- Enum.with_index(@line)}>
          <span :if={index > 0 or @reading.credits != []}> · </span>{part}
        </span>
      </p>

      <div class="flex flex-wrap items-center gap-x-4 gap-y-2">
        <%!-- §15.3: where what the line says came from. A reading's names, credits and
              date are read from its files' tags and from nothing else. --%>
        <p id="listening-stated" class="text-body-sm text-on-surface-muted">
          {stated(@reading.held_in.files)}
        </p>

        <button
          :if={!@naming}
          type="button"
          id="listening-not-right"
          phx-click="name-it"
          aria-label="Not right? Give this the name it should have"
          class={[
            "min-h-target-touch shrink-0 rounded-md px-3 text-body-sm text-on-surface-strong",
            "border-[length:var(--sys-border-width-hairline)] border-border-strong",
            "hover:bg-fill-subtle-strong"
          ]}
        >
          Not right?
        </button>
      </div>

      <.form
        :if={@naming}
        for={%{}}
        as={:naming}
        id="listening-naming"
        phx-submit="rename"
        class="flex flex-wrap items-end gap-3"
      >
        <label class="flex min-w-0 grow flex-col gap-1 text-body-sm text-on-surface-muted">
          The name this should have
          <input
            type="text"
            name="name"
            value={@name}
            required
            phx-mounted={JS.focus()}
            class={[
              "min-h-target-touch rounded-md bg-surface-base px-3 text-body-md text-on-surface-strong",
              "border-[length:var(--sys-border-width-component)] border-border-component"
            ]}
          />
        </label>
        <button
          type="submit"
          id="listening-name-it"
          class="min-h-target-touch rounded-md bg-fill-solid px-4 text-body-md font-medium text-on-fill hover:bg-fill-solid-strong"
        >
          Name it
        </button>
        <button
          type="button"
          id="listening-keep-name"
          phx-click="leave-name"
          class="min-h-target-touch rounded-md px-4 text-body-md text-on-surface-strong hover:bg-fill-subtle-strong"
        >
          Keep the name it has
        </button>
      </.form>

      <p :if={@named} id="listening-named" class="text-body-sm text-on-surface-muted">{@named}</p>
    </div>
    """
  end

  # Who it credits, each a door to their own page. Where the people who wrote it are the
  # people who read it, they are named once.
  attr :credits, :list, required: true

  defp credited(assigns) do
    assigns =
      assign(
        assigns,
        :said,
        if(Facts.read_by_its_authors?(assigns.credits),
          do: [%{words: "Written and read by", agents: authors(assigns.credits)}],
          else:
            for(
              credit <- assigns.credits,
              do: %{words: in_role(credit.role), agents: credit.agents}
            )
        )
      )

    # Written compactly and kept from the formatter: a line break between a name and the
    # comma after it is a space a person reads.
    ~H"""
    <span :for={{credit, index} <- Enum.with_index(@said)} phx-no-format><span :if={index > 0}> · </span>{credit.words <> " "}<span :for={{agent, at} <- Enum.with_index(credit.agents)}>{joined(at, length(credit.agents))}<.link id={"listening-credit-#{agent.id}"} navigate={"/#{Native.paths()[agent.kind]}/#{agent.id}"} class="text-on-surface-strong underline decoration-border-strong underline-offset-4">{agent.name}</.link></span></span>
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
            "bg-class-audio text-body-md font-medium text-on-class"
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
            "border-[length:var(--sys-border-width-hairline)] border-border-strong",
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
            "border-[length:var(--sys-border-width-hairline)] border-border-strong",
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
      <span class="inline-flex items-center gap-1 rounded-full bg-status-success px-3 py-1 text-body-sm font-medium text-on-status-success">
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
        "inline-flex items-center gap-1 rounded-full px-3 py-1 text-body-sm font-medium text-on-surface-strong",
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
      class="inline-flex min-h-target-touch items-center gap-1 rounded-full bg-status-error px-3 text-body-sm font-medium text-on-status-error"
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
              "flex min-h-target-touch w-full flex-col justify-center gap-1.5 rounded-sm px-3 text-left",
              "border-l-[length:var(--sys-border-width-component)] hover:bg-fill-subtle-strong",
              if(index == @at,
                do: "border-border-strong bg-fill-subtle font-medium",
                else: "border-transparent"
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

  # Who published it, when it was issued and how long it runs, each where it is recorded.
  defp line(reading, length_ms) do
    publishers = if reading.issuers != [], do: Enum.join(reading.issuers, " / ")

    Enum.reject([publishers, reading.issued, length_ms && Medium.clock(length_ms)], &is_nil/1)
  end

  defp stated(1), do: "Names, credits and date as the file's tags state them"
  defp stated(_files), do: "Names, credits and date as the files' tags state them"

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
