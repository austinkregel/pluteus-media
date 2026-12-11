defmodule PluteusWeb.Transport do
  @moduledoc """
  The persistent transport ([spec-10] §12.3), rendered from the queue's current entry.

  A control's accessible name states the action it will perform, so play reads *Play*
  while paused. The position's readable value is in `aria-valuetext`, which is announced
  on every change where a name is announced once.

  Volume and mute are the client's own and reach no server.

  Playback speed is drawn for the categories that carry spoken word and for nothing else
  (§12.3), which the surfaces registry's `spoken_word` table names.
  """
  use PluteusWeb, :html

  alias Pluteus.Continuity.Registry, as: Continuity
  alias Pluteus.Listening
  alias Pluteus.Playback
  alias Pluteus.Preferences.Registry, as: PreferencesRegistry
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Absence
  alias PluteusWeb.Picture
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  @doc """
  The bar, from what the transport is showing.
  """
  attr :showing, :map, required: true

  attr :cover, :map,
    default: nil,
    doc: "the thumbnail of what is playing, from `PluteusWeb.Pictures`"

  attr :moved, :integer, required: true, doc: "how many times the server has moved the element"
  attr :speed, :string, required: true, doc: "the principal's playback speed"
  attr :playing?, :boolean, default: false
  attr :queue_open?, :boolean, default: false

  attr :offering, :any,
    default: nil,
    doc: "the next member being offered at the end, or nil"

  attr :offer_seconds, :integer, default: 0, doc: "how long the offer has left"

  def bar(assigns) do
    assigns =
      assigns
      |> assign(:steps, Surfaces.seek_granularity("millisecond"))
      |> assign(:seek, Surfaces.seek_intervals())
      |> assign(:extent, extent(assigns.showing))
      |> assign(:refusal, refusal(assigns.showing))

    ~H"""
    <%!-- Two rows: the position over the whole width, so the slider is as long as the bar
          allows, and beneath it what is playing and the controls acting on it. --%>
    <div
      id="transport"
      phx-hook="MediaSession"
      data-back={@seek.back}
      data-forward={@seek.forward}
      class={[
        "flex flex-col gap-3 px-4 pt-3 pb-4 sm:px-6",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      <.medium
        :if={@refusal == nil}
        showing={@showing}
        moved={@moved}
        speed={speed_for(@showing, @speed)}
        playing?={@playing?}
      />

      <.offer :if={@offering} next={@offering} seconds={@offer_seconds} />

      <.queue :if={@queue_open?} showing={@showing} />

      <.position
        showing={@showing}
        extent={@extent}
        steps={@steps}
        disabled?={@extent == nil or @refusal != nil}
      />

      <div class="flex flex-wrap items-center gap-x-4 gap-y-2">
        <.standing_for showing={@showing} cover={@cover} />

        <span class="flex min-w-0 flex-1 flex-col gap-0.5 sm:w-70 sm:flex-none">
          <span dir="auto" class="truncate text-body-sm text-on-surface-strong">
            {@showing.name}
          </span>
          <span
            :if={@refusal || @showing.chapters == []}
            class="truncate text-caption text-on-surface-muted"
          >
            {@refusal || by(@showing)}
          </span>
          <%!-- A reading says which chapter it is in, which the hook keeps current as it
                plays: the position here is where it was when this was rendered. --%>
          <span
            :if={!@refusal && @showing.chapters != []}
            id="transport-chapter"
            class="truncate text-caption text-on-surface-muted"
          >
            {in_chapter(@showing.chapters, @showing.position_ms, @extent)}
          </span>
        </span>

        <%!-- Below the breakpoint the volume stays on the line with what is playing, and the
              controls and the speed each take a line of their own after it: a line of
              controls that fits whole, rather than one control left alone on a line. --%>
        <div class="max-sm:order-1 max-sm:w-full">
          <.controls
            showing={@showing}
            playing?={@playing?}
            refused?={@refusal != nil}
            queue_open?={@queue_open?}
            seek={@seek}
            unseekable?={@extent == nil or @refusal != nil}
          />
        </div>

        <div :if={Surfaces.spoken_word?(@showing.category)} class="max-sm:order-2 max-sm:w-full">
          <.speed speed={@speed} />
        </div>

        <span class="hidden grow sm:block"></span>

        <.volume />
      </div>
    </div>
    """
  end

  # §12.3's speed is for spoken word only: anything else plays as it was recorded,
  # whatever the principal listens to a book at.
  defp speed_for(%{category: category}, speed) do
    if Surfaces.spoken_word?(category), do: speed, else: "1"
  end

  # §12.3: chosen without dragging, so a group of choices rather than a slider. Native
  # radios (A.2.7): the browser makes the group one tab stop and moves the choice with the
  # arrow keys, forced colours draws which is checked from the element itself, and the
  # house ring marks the focused one. Each label is the whole target.
  attr :speed, :string, required: true

  defp speed(assigns) do
    assigns =
      assign(assigns, :speeds, Map.fetch!(PreferencesRegistry.domain("playback_speed"), "values"))

    ~H"""
    <form id="transport-speed" phx-change="transport-speed">
      <%!-- Wraps, so at 320px the choices go to a second line rather than past an edge
            the shell clips and nothing scrolls to. --%>
      <fieldset class="flex flex-wrap items-center gap-1">
        <legend class="sr-only">Playback speed</legend>
        <span aria-hidden="true" class="me-1 text-body-sm text-on-surface-muted">Speed</span>
        <label
          :for={speed <- @speeds}
          class={[
            "inline-flex min-h-target-touch cursor-pointer items-center gap-1 rounded-md px-2",
            "text-body-sm hover:bg-fill-subtle-strong",
            if(speed == @speed, do: "text-on-surface-strong", else: "text-on-surface-muted")
          ]}
        >
          <input
            type="radio"
            id={"transport-speed-#{String.replace(speed, ".", "-")}"}
            name="speed"
            value={speed}
            checked={speed == @speed}
            aria-label={"#{speed} times"}
            class="size-4 shrink-0 accent-fill-solid"
          />
          <span aria-hidden="true">{speed}×</span>
        </label>
      </fieldset>
    </form>
    """
  end

  # Said, not left to a glyph and a hue, which §5.3 and A.2.6 each forbid being the only
  # carrier.
  defp by(%{credited: [], category: category}), do: kind_of(category)

  defp by(%{credited: credited, category: category}),
    do: "#{Enum.map_join(credited, ", ", &Words.isolated/1)} · #{kind_of(category)}"

  defp kind_of(nil), do: Absence.words("not_yet_examined")
  defp kind_of(category), do: Surfaces.category_icon(category).one

  # The cover over the category glyph, or over A.8.8's marker where the kind is unrecorded.
  attr :showing, :map, required: true
  attr :cover, :map, default: nil

  defp standing_for(assigns) do
    category = assigns.showing.category
    assigns = assign(assigns, :mark, category && Surfaces.category_icon(category))

    ~H"""
    <span
      id="transport-standing"
      class={[
        "flex size-12 shrink-0 items-center justify-center overflow-hidden rounded-md",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-base"
      ]}
    >
      <Picture.picture id="transport-cover" picture={@cover} loading="eager">
        <.icon :if={@mark} name={@mark.glyph} class={hue(@mark.class)} />
        <.icon :if={!@mark} name="state-not-yet-examined-mini" class="text-on-surface-muted" />
      </Picture.picture>
    </span>
    """
  end

  # A.9.3's toolbar: one tab stop, arrow keys within it, the seek pair among its buttons.
  # Both sliders stay outside, per A.9.4 — a slider consumes the keys a toolbar navigates
  # with.
  attr :showing, :map, required: true
  attr :playing?, :boolean, required: true
  attr :refused?, :boolean, required: true
  attr :queue_open?, :boolean, required: true
  attr :seek, :map, required: true
  attr :unseekable?, :boolean, required: true

  defp controls(%{showing: %{chapters: [_one | _more]}} = assigns) do
    first? = assigns.showing.index == 0
    last? = Playback.next_after(assigns.showing) == nil
    at = chapter_at(assigns.showing.chapters, assigns.showing.position_ms)

    assigns =
      assigns
      |> assign(:entry_before?, not first?)
      |> assign(:entry_after?, not last?)
      |> assign(:no_previous?, at == 0 and first?)
      |> assign(:no_next?, at == length(assigns.showing.chapters) - 1 and last?)

    ~H"""
    <%!-- A reading steps by chapter: previous and next take the person to where the chapter
          before or after begins, and past the first or the last to the entry beside it.
          The hook does the stepping, since it is the one that knows which chapter is
          playing now, and keeps each control's state as the chapter changes. --%>
    <div id="transport-controls" role="toolbar" aria-label="Transport" class={toolbar()}>
      <button
        type="button"
        id="transport-previous"
        data-chapter="previous"
        data-entry={to_string(@entry_before?)}
        disabled={@no_previous?}
        aria-label="The chapter before this one"
        class={control()}
      >
        <.icon name="previous-mini" />
      </button>

      <.back seek={@seek} disabled?={@unseekable?} />
      <.play_control playing?={@playing?} refused?={@refused?} />
      <.forward seek={@seek} disabled?={@unseekable?} />

      <button
        type="button"
        id="transport-next"
        data-chapter="next"
        data-entry={to_string(@entry_after?)}
        disabled={@no_next?}
        aria-label="The chapter after this one"
        class={control()}
      >
        <.icon name="next-mini" />
      </button>

      <.mute_control />
      <.queue_control showing={@showing} queue_open?={@queue_open?} />
    </div>
    """
  end

  defp controls(assigns) do
    assigns =
      assigns
      |> assign(:first?, assigns.showing.index == 0)
      |> assign(:last?, Playback.next_after(assigns.showing) == nil)

    ~H"""
    <div id="transport-controls" role="toolbar" aria-label="Transport" class={toolbar()}>
      <button
        type="button"
        id="transport-previous"
        phx-click="transport-previous"
        disabled={@first?}
        aria-label="The entry before this one"
        class={control()}
      >
        <.icon name="previous-mini" />
      </button>

      <.back seek={@seek} disabled?={@unseekable?} />
      <.play_control playing?={@playing?} refused?={@refused?} />
      <.forward seek={@seek} disabled?={@unseekable?} />

      <button
        type="button"
        id="transport-next"
        phx-click="transport-next"
        disabled={@last?}
        aria-label="The entry after this one"
        class={control()}
      >
        <.icon name="next-mini" />
      </button>

      <.mute_control />
      <.queue_control showing={@showing} queue_open?={@queue_open?} />
    </div>
    """
  end

  # A.8.5: at this size the glyph draws no numeral, so the interval is in the name.
  attr :seek, :map, required: true
  attr :disabled?, :boolean, required: true

  defp back(assigns) do
    ~H"""
    <button
      type="button"
      id="transport-back"
      disabled={@disabled?}
      aria-label={"Back #{seconds(@seek.back)} seconds"}
      class={control()}
    >
      <.icon name="back-10-mini" />
    </button>
    """
  end

  attr :seek, :map, required: true
  attr :disabled?, :boolean, required: true

  defp forward(assigns) do
    ~H"""
    <button
      type="button"
      id="transport-forward"
      disabled={@disabled?}
      aria-label={"Forward #{seconds(@seek.forward)} seconds"}
      class={control()}
    >
      <.icon name="forward-30-mini" />
    </button>
    """
  end

  attr :playing?, :boolean, required: true
  attr :refused?, :boolean, required: true

  defp play_control(assigns) do
    ~H"""
    <button
      type="button"
      id="transport-play"
      phx-click="transport-play"
      disabled={@refused?}
      aria-label={if @playing?, do: "Pause", else: "Play"}
      class={control()}
    >
      <.icon name={if @playing?, do: "hero-pause-mini", else: "hero-play-mini"} />
    </button>
    """
  end

  defp mute_control(assigns) do
    ~H"""
    <button
      type="button"
      id="transport-mute"
      aria-label="Mute"
      aria-pressed="false"
      class={["group", control()]}
    >
      <%!-- A.8.3's separate indicator, carried by the glyph because a pressed state
            drawn in colour is the system's for both states under forced colours. --%>
      <.icon name="hero-speaker-wave-mini" class="group-aria-pressed:hidden" />
      <.icon name="hero-speaker-x-mark-mini" class="hidden group-aria-pressed:block" />
    </button>
    """
  end

  attr :showing, :map, required: true
  attr :queue_open?, :boolean, required: true

  defp queue_control(assigns) do
    ~H"""
    <button
      type="button"
      id="transport-queue-toggle"
      phx-click="transport-queue"
      aria-expanded={to_string(@queue_open?)}
      aria-controls="transport-queue"
      aria-label={queue_said(length(@showing.queue))}
      class={control()}
    >
      <.icon name="hero-queue-list-mini" />
    </button>
    """
  end

  defp queue_said(0), do: "The queue, empty"
  defp queue_said(1), do: "The queue, 1 entry"
  defp queue_said(count), do: "The queue, #{count} entries"

  # A native range with a step: §17.5 forbids requiring a drag, and A.2.7 assigns
  # semantic colour from element semantics, which a div with a role does not receive.
  #
  # At every width: §12.3 asks for volume on the transport, and a phone is where a person
  # most often has no other control of it to hand. Narrower there.
  #
  # The level is written beside it in figures, out of the accessible tree, since the
  # slider's own value already says it to anyone hearing the page.
  defp volume(assigns) do
    ~H"""
    <div class="flex items-center gap-3">
      <label for="transport-volume" class="sr-only">Volume</label>
      <input
        type="range"
        id="transport-volume"
        min="0"
        max="100"
        step="5"
        value="100"
        aria-valuetext="100 per cent"
        class="min-h-target-touch w-16 sm:w-32 accent-fill-solid"
      />
      <span
        id="transport-volume-level"
        aria-hidden="true"
        class="w-10 font-mono text-caption text-on-surface-muted"
      >
        100%
      </span>
    </div>
    """
  end

  attr :showing, :map, required: true
  attr :extent, :any, required: true
  attr :steps, :map, required: true
  attr :disabled?, :boolean, required: true

  defp position(assigns) do
    ~H"""
    <%!-- A timeline runs as time does, from the start at the left, whatever the direction
          of the words around it ([spec-10] §7): the clocks, the slider and its marks
          are one figure and stay in that order. --%>
    <div dir="ltr" class="flex min-w-0 items-center gap-3">
      <span
        id="transport-elapsed"
        class="w-16 shrink-0 font-mono text-caption text-on-surface-muted"
      >
        {clock(@showing.position_ms)}
      </span>

      <div class="relative flex grow items-center">
        <label for="transport-position" class="sr-only">{position_named(@showing)}</label>
        <input
          type="range"
          id="transport-position"
          min="0"
          max={@extent || 0}
          step={@steps["small"]}
          value={@showing.position_ms}
          disabled={@disabled?}
          aria-valuetext={spoken(@showing, @extent)}
          class="min-h-target-touch w-full accent-fill-solid"
        />

        <%!-- Where each chapter begins, above the track. Never in the accessible tree: the
              slider says which chapter its value is in. Placed from the middle of the
              slider's box, where its track sits, so they stay beside the track at the
              height the touch floor gives the box. --%>
        <span
          :for={at <- Medium.marks(Listening.starts(@showing.chapters), @extent)}
          aria-hidden="true"
          class="pointer-events-none absolute bottom-1/2 mb-2 h-1.5 w-0.5 bg-border-strong"
          style={"left: #{at}%"}
        >
        </span>
      </div>

      <span class="w-16 shrink-0 text-end font-mono text-caption text-on-surface-muted">
        {clock(@extent)}
      </span>
    </div>
    """
  end

  # Named for what it runs over, so the slider says whose position it is.
  defp position_named(%{category: nil}), do: "Position"

  defp position_named(%{category: category}),
    do: "Position in this #{Words.lowercased(Surfaces.category_icon(category).one)}"

  # The parts travel as data because a holding in several files is one sequence: a
  # position is against the whole, which no single source can express.
  attr :showing, :map, required: true
  attr :moved, :integer, required: true
  attr :speed, :string, required: true
  attr :playing?, :boolean, required: true

  defp medium(assigns) do
    ~H"""
    <audio
      id="transport-medium"
      data-parts={parts(@showing)}
      data-from={from(@showing)}
      data-to={to(@showing)}
      data-position={@showing.position_ms}
      data-moved={@moved}
      data-speed={@speed}
      data-playing={to_string(@playing?)}
      data-res={@showing.res_id}
      data-chapters={chapters(@showing.chapters)}
      data-interval={Continuity.reporting_interval_ms()}
      class="hidden"
    >
    </audio>
    """
  end

  # §12.4's offer: a visible interval before it acts, cancellable, and no audio begins
  # unasked.
  attr :next, :map, required: true
  attr :seconds, :integer, required: true

  defp offer(assigns) do
    ~H"""
    <div
      id="transport-offer"
      class={[
        "flex items-center gap-3 rounded-md px-3 py-2",
        "border-[length:var(--sys-border-width-component)] border-border-strong",
        "bg-surface-overlay"
      ]}
    >
      <span class="grow truncate text-body-sm text-on-surface-strong">
        Next: <bdi>{@next.name}</bdi>, in {@seconds} {if @seconds == 1,
          do: "second",
          else: "seconds"}
      </span>

      <.button
        type="button"
        id="transport-offer-take"
        phx-click="transport-offer-take"
        variant="strong"
        class="shrink-0"
      >
        Play it now
      </.button>

      <.button
        type="button"
        id="transport-offer-cancel"
        phx-click="transport-offer-cancel"
        variant="bare"
        class="shrink-0"
      >
        Stop here
      </.button>
    </div>
    """
  end

  attr :showing, :map, required: true

  defp queue(assigns) do
    assigns = assign(assigns, :entries, appearances(assigns.showing.queue))

    ~H"""
    <section id="transport-queue" aria-label="The queue" class="max-h-48 overflow-y-auto">
      <ol class="flex flex-col">
        <li :for={{entry, index, appearance} <- @entries}>
          <button
            type="button"
            id={"queued-#{entry.res_id}-#{appearance}"}
            phx-click="transport-jump"
            phx-value-index={index}
            aria-current={index == @showing.index && "true"}
            class={[
              "min-h-target-touch flex w-full items-center gap-3 px-2 text-start",
              "hover:bg-fill-subtle-strong",
              index == @showing.index && "bg-fill-subtle"
            ]}
          >
            <span class="w-6 shrink-0 font-mono text-caption text-on-surface-muted">
              {index + 1}
            </span>
            <span dir="auto" class="truncate text-body-sm text-on-surface-strong">
              {entry.name}
            </span>
          </button>
        </li>
      </ol>
    </section>
    """
  end

  # A queue may hold one track twice, so an entry is named by its res and by which
  # appearance of it this is. Counted from the queue's own order rather than taken from
  # the index, so removing another entry leaves this one's identity where it was.
  defp appearances(queue) do
    {entries, _seen} =
      queue
      |> Enum.with_index()
      |> Enum.map_reduce(%{}, fn {entry, index}, seen ->
        appearance = Map.get(seen, entry.res_id, 0) + 1
        {{entry, index, appearance}, Map.put(seen, entry.res_id, appearance)}
      end)

    entries
  end

  # spec-01 §8.4's recorded figure, which §13.2's thresholds also measure against.
  defp extent(%{extent_ms: extent_ms}), do: extent_ms

  defp refusal(%{playable: {:error, refusal}}), do: Playback.why(refusal)
  defp refusal(%{playable: {:ok, _playable}}), do: nil

  defp parts(%{playable: {:ok, %{parts: parts}}}) do
    Jason.encode!(
      for part <- parts do
        %{src: ~p"/assets/#{part.asset_id}/content", duration_ms: part.duration_ms}
      end
    )
  end

  defp from(%{playable: {:ok, %{from_ms: from}}}), do: from
  defp to(%{playable: {:ok, %{to_ms: to}}}), do: to

  # Where each chapter begins and what it is called, which is what the hook steps by and
  # names as the reading plays.
  defp chapters(chapters) do
    Jason.encode!(for chapter <- chapters, do: %{name: chapter.name, start_ms: chapter.start_ms})
  end

  # Which chapter a position is in: the last to begin at or before it. A position before
  # the first begins is counted in the first, since there is no chapter before it to be in.
  defp chapter_at(chapters, position_ms) do
    chapters
    |> Enum.with_index()
    |> Enum.filter(fn {chapter, _index} -> chapter.start_ms <= position_ms end)
    |> List.last({nil, 0})
    |> elem(1)
  end

  # The line beneath a reading's name, said the way the hook says it so the two agree.
  defp in_chapter(chapters, position_ms, extent) do
    at = chapter_at(chapters, position_ms)
    chapter = Enum.at(chapters, at)
    where = "Chapter #{Words.isolated(chapter.name)}, #{at + 1} of #{length(chapters)}"

    case extent do
      nil -> "#{where} · #{clock(position_ms)}"
      extent -> "#{where} · #{clock(position_ms)} of #{clock(extent)}"
    end
  end

  # A place in the whole, since a bare figure says nothing about how far through, and in a
  # reading which chapter that place is in. In words, because it is heard.
  defp spoken(%{position_ms: position_ms, chapters: chapters}, extent) do
    whole =
      case extent do
        nil -> "#{Medium.in_words(position_ms)}, of a length not recorded"
        extent -> "#{Medium.in_words(position_ms)} of #{Medium.in_words(extent)}"
      end

    case chapters do
      [] ->
        whole

      chapters ->
        "#{whole}, in chapter " <>
          Words.isolated(Enum.at(chapters, chapter_at(chapters, position_ms)).name)
    end
  end

  # Hours where there are hours, said as the medium's own surfaces say them: a reading of
  # three hours said in minutes alone is a figure nobody reads as a time.
  defp clock(milliseconds), do: Medium.clock(milliseconds)

  defp seconds(milliseconds), do: div(milliseconds, 1000)

  # Wraps, so at 320px its buttons go to a second line rather than past an edge the shell
  # clips and nothing scrolls to.
  # No gap below the breakpoint: every control is a 48px target with its own padding, and
  # the gaps are what pushed the last of them past a phone's width onto a line alone.
  defp toolbar, do: "flex flex-wrap items-center gap-0 sm:gap-1"

  # The touch floor: A.4.2 sizes for the coarsest pointer present, and §4.2 puts a phone
  # in scope. The engaged rung is the strong one because the bar is a raised surface, and
  # A.2.2 gives that surface and a resting fill the same ramp step.
  defp control do
    [
      "min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center",
      "rounded-md text-on-surface-strong hover:bg-fill-subtle-strong",
      "disabled:text-on-surface-muted disabled:hover:bg-transparent"
    ]
  end

  defp hue(class), do: Picture.hue(class)
end
