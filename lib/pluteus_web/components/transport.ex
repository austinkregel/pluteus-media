defmodule PluteusWeb.Transport do
  @moduledoc "The persistent transport, rendered from the queue's current entry."
  use PluteusWeb, :html

  alias Pluteus.Continuity.Registry, as: Continuity
  alias Pluteus.Listening
  alias Pluteus.Playback
  alias Pluteus.Preferences.Registry, as: PreferencesRegistry
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Absence
  alias PluteusWeb.NextMember
  alias PluteusWeb.Picture
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  @doc "The bar, from what the transport is showing."
  attr :showing, :map, required: true

  attr :cover, :map,
    default: nil,
    doc: "the thumbnail of what is playing"

  attr :moved, :integer, required: true, doc: "how many times the server has moved the element"
  attr :speed, :string, required: true, doc: "the principal's playback speed"
  attr :playing?, :boolean, default: false
  attr :queue_open?, :boolean, default: false

  attr :offering, :any,
    default: nil,
    doc: "the next member being offered at the end, or nil"

  attr :offer_seconds, :integer,
    default: nil,
    doc: "how long the offer has left, or nil where it waits to be taken"

  def bar(assigns) do
    assigns =
      assigns
      |> assign(:steps, Surfaces.seek_granularity("millisecond"))
      |> assign(:seek, Surfaces.seek_intervals())
      |> assign(:extent, extent(assigns.showing))
      |> assign(:refusal, refusal(assigns.showing))

    ~H"""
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

      <NextMember.offer
        :if={@offering}
        id="transport-offer"
        name={@offering.name}
        seconds={@offer_seconds}
        take="transport-offer-take"
        cancel="transport-offer-cancel"
      />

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
          <span
            :if={!@refusal && @showing.chapters != []}
            id="transport-chapter"
            class="truncate text-caption text-on-surface-muted"
          >
            {in_chapter(@showing.chapters, @showing.position_ms, @extent)}
          </span>
        </span>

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

  defp speed_for(%{category: category}, speed) do
    if Surfaces.spoken_word?(category), do: speed, else: "1"
  end

  attr :speed, :string, required: true

  defp speed(assigns) do
    assigns =
      assign(assigns, :speeds, Map.fetch!(PreferencesRegistry.domain("playback_speed"), "values"))

    ~H"""
    <form id="transport-speed" phx-change="transport-speed">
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

  defp by(%{credited: [], category: category}), do: kind_of(category)

  defp by(%{credited: credited, category: category}),
    do: "#{Enum.map_join(credited, ", ", &Words.isolated/1)} · #{kind_of(category)}"

  defp kind_of(nil), do: Absence.words("not_yet_examined")
  defp kind_of(category), do: Surfaces.category_icon(category).one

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
    <div id="transport-controls" role="toolbar" aria-label="Transport" class={toolbar()}>
      <button
        type="button"
        id="transport-previous"
        data-chapter="previous"
        data-entry={to_string(@entry_before?)}
        disabled={@no_previous?}
        aria-label="Previous chapter"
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
        aria-label="Next chapter"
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
        aria-label="Previous entry"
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
        aria-label="Next entry"
        class={control()}
      >
        <.icon name="next-mini" />
      </button>

      <.mute_control />
      <.queue_control showing={@showing} queue_open?={@queue_open?} />
    </div>
    """
  end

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

  defp position_named(%{category: nil}), do: "Position"

  defp position_named(%{category: category}),
    do: "Position in this #{Words.lowercased(Surfaces.category_icon(category).one)}"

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

  defp extent(%{extent_ms: extent_ms}), do: extent_ms

  defp refusal(%{playable: {:error, refusal}}), do: Playback.why(refusal)
  defp refusal(%{playable: {:ok, _playable}}), do: nil

  defp parts(%{playable: {:ok, %{parts: parts}}}), do: Medium.sources(parts)

  defp from(%{playable: {:ok, %{from_ms: from}}}), do: from
  defp to(%{playable: {:ok, %{to_ms: to}}}), do: to

  defp chapters(chapters) do
    Jason.encode!(for chapter <- chapters, do: %{name: chapter.name, start_ms: chapter.start_ms})
  end

  defp chapter_at(chapters, position_ms) do
    chapters
    |> Enum.with_index()
    |> Enum.filter(fn {chapter, _index} -> chapter.start_ms <= position_ms end)
    |> List.last({nil, 0})
    |> elem(1)
  end

  defp in_chapter(chapters, position_ms, extent) do
    at = chapter_at(chapters, position_ms)
    chapter = Enum.at(chapters, at)
    where = "Chapter #{Words.isolated(chapter.name)}, #{at + 1} of #{length(chapters)}"

    case extent do
      nil -> "#{where} · #{clock(position_ms)}"
      extent -> "#{where} · #{clock(position_ms)} of #{clock(extent)}"
    end
  end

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

  defp clock(milliseconds), do: Medium.clock(milliseconds)

  defp seconds(milliseconds), do: div(milliseconds, 1000)

  defp toolbar, do: "flex flex-wrap items-center gap-0 sm:gap-1"

  defp control do
    [
      "min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center",
      "rounded-md text-on-surface-strong hover:bg-fill-subtle-strong",
      "disabled:text-on-surface-muted disabled:hover:bg-transparent"
    ]
  end

  defp hue(class), do: Picture.hue(class)
end
