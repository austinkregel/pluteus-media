defmodule PluteusWeb.Surfaces.Medium do
  @moduledoc """
  What every surface holding a medium of its own carries: the band naming the holding,
  and §12.3's controls.

  Shared so a player and a transport agree on what a seek step is and what a position
  reads as. §12.3 asks the same of both.
  """

  use PluteusWeb, :html

  alias Pluteus.Continuity.Registry, as: Continuity
  alias Pluteus.Playback
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @doc """
  The kind, the name, what distinguishes the holding, and a way back.

  Back is the browser's own history rather than a link to one surface: a person reached
  this from wherever they reached it from, and a link that guessed would take them
  somewhere they had not been.

  `said` is the line beneath the name — who made it, when, how long it runs — each part
  present only where something recorded it. `alternatives` is §8.1's door to the other
  versions, which the surface carrying the primary action has to carry too, with the count
  stated; it is absent where there are none. `about` is the address of the holding's own
  page — its facts, credits, copies and notes — for a surface whose page is not where a
  person lands, and it sits quiet beside the versions because using the holding is what
  the surface is for.
  """
  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :said, :list, default: []
  attr :alternatives, :map, default: nil
  attr :about, :string, default: nil

  def band(assigns) do
    ~H"""
    <header class={[
      "flex shrink-0 flex-wrap items-end gap-4 px-4 py-4 sm:px-6",
      "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
    ]}>
      <.button
        type="button"
        id="surface-back"
        onclick="history.back()"
        variant="subtle"
        class="shrink-0"
      >
        Back
      </.button>

      <div class="flex min-w-0 flex-col gap-1">
        <.kind category={@category} />
        <h1 dir="auto" class="truncate text-title-lg font-medium text-on-surface-strong">
          {@name}
        </h1>
        <p :if={@said != []} id="surface-said" class="text-body-sm text-on-surface-muted">
          {Enum.join(@said, " · ")}
        </p>
      </div>

      <span class="grow"></span>

      <.link
        :if={@about}
        id="surface-about"
        navigate={@about}
        class="min-h-target-touch inline-flex shrink-0 items-center gap-2 px-3 text-body-md text-on-surface-strong"
      >
        <.icon name="hero-information-circle-mini" />
        <span class="border-b-[length:var(--sys-border-width-hairline)] border-border-strong">
          About this {String.downcase(Surfaces.category_icon(@category).one)}
        </span>
      </.link>

      <.button
        :if={@alternatives}
        id="surface-alternatives"
        navigate={@alternatives.at}
        variant="subtle"
        class="shrink-0"
      >
        {versions(@alternatives.count)}
      </.button>
    </header>
    """
  end

  defp versions(1), do: "1 other version"
  defp versions(count), do: "#{count} other versions"

  @doc """
  What kind of holding this is, in the household's word for it and under its own glyph.

  The glyph carries the category and the colour the broad class, which is the division
  §20 draws: twelve categories over five hues, because a hue groups and a glyph
  identifies.
  """
  attr :category, :string, required: true

  def kind(assigns) do
    ~H"""
    <span class="flex items-center gap-2 text-body-sm text-on-surface-muted">
      <.icon name={Surfaces.category_icon(@category).glyph} class={hue(@category)} />
      {Surfaces.category_icon(@category).one}
    </span>
    """
  end

  defp hue(category) do
    case Surfaces.category_icon(category).class do
      "video" -> "text-class-video"
      "audio" -> "text-class-audio"
      "image" -> "text-class-image"
      "text" -> "text-class-text"
      "software" -> "text-class-software"
      "package" -> "text-class-package"
    end
  end

  @doc """
  §12.3's controls, acting on the element the hook is pointed at.

  The position slider sits outside the toolbar (A.9.4): a slider consumes the arrow keys
  a toolbar navigates with. Each control is disabled until the hook reaches the medium
  and enables it, so one that cannot act never looks as though it can (§17.3).

  Identified by the res it plays, so a page moving from one episode to the next gets
  controls of that episode's own rather than the last one's with its length and its frames
  still on them, while the element and the stage around it stay where they are.

  The parts travel as data because a holding in several files is one sequence: a position
  is against the whole, which no single source can express.
  """
  attr :medium, :string, required: true
  attr :res, :string, required: true, doc: "the manifestation a position is reported against"
  attr :parts, :list, required: true, doc: "the files in order, as `Pluteus.Playback` answers"
  attr :from, :any, default: nil, doc: "where the holding begins in what carries it"
  attr :to, :any, default: nil, doc: "where the holding ends in what carries it"
  attr :at, :integer, default: 0, doc: "where in the holding it is opened"
  attr :starting?, :boolean, default: false, doc: "whether a person asked for it to play"
  attr :extent, :any, required: true
  attr :marks, :list, default: []
  attr :trickplay, :any, default: nil

  def controls(assigns) do
    assigns =
      assigns
      |> assign(:seek, Surfaces.seek_intervals())
      |> assign(:steps, Surfaces.seek_granularity("millisecond"))
      |> assign(:interval, Continuity.reporting_interval_ms())

    ~H"""
    <div
      id={"player-transport-#{@res}"}
      phx-hook="Player"
      phx-update="ignore"
      data-medium={@medium}
      data-parts={sources(@parts)}
      data-from={@from}
      data-to={@to}
      data-at={@at}
      data-starting={to_string(@starting?)}
      data-interval={@interval}
      data-back={@seek.back}
      data-forward={@seek.forward}
      data-small={@steps["small"]}
      data-large={@steps["large"]}
      class={[
        "flex shrink-0 flex-col gap-3",
        "in-[:fullscreen]:rounded-md in-[:fullscreen]:bg-surface-overlay in-[:fullscreen]:p-3"
      ]}
    >
      <%!-- A timeline runs as time does, from the start at the left, whatever the
            direction of the words around it ([spec-10] §7). --%>
      <div dir="ltr" class="flex items-center gap-3">
        <span
          id="player-elapsed"
          class="w-16 shrink-0 text-end font-mono text-caption text-on-surface-muted"
        >
          {clock(@at)}
        </span>

        <div class="relative flex grow items-center">
          <label for="player-position" class="sr-only">Position</label>
          <input
            type="range"
            id="player-position"
            min="0"
            max={@extent || 0}
            step="1000"
            value={@at}
            disabled
            aria-valuetext={spoken(@at, @extent)}
            class="min-h-target-touch w-full accent-fill-solid"
          />

          <span
            :for={at <- @marks}
            aria-hidden="true"
            class="pointer-events-none absolute top-1/2 h-6 w-0.5 -translate-y-1/2 bg-border-strong"
            style={"left: #{at}%"}
          >
          </span>

          <%!-- §11.3's frames. Hidden until the slider is moved and never in the
                accessible tree: it is the picture a person is already looking at,
                shown at a position they have not committed to, and the position
                itself is what the slider announces. --%>
          <span
            :if={@trickplay}
            id="player-trickplay"
            aria-hidden="true"
            hidden
            data-at={@trickplay.at}
            data-interval={@trickplay.interval}
            data-columns={@trickplay.columns}
            data-frames={@trickplay.frames}
            data-frame-width={@trickplay.frame_width}
            data-frame-height={@trickplay.frame_height}
            class={[
              "pointer-events-none absolute bottom-full overflow-hidden rounded-md",
              "border-[length:var(--sys-border-width-component)] border-border-strong",
              "bg-surface-base bg-no-repeat"
            ]}
          >
          </span>
        </div>

        <span
          id="player-remaining"
          class="w-16 shrink-0 font-mono text-caption text-on-surface-muted"
        >
          {clock(@extent)}
        </span>
      </div>

      <div class="flex flex-wrap items-center gap-2">
        <div
          id="player-controls"
          role="toolbar"
          aria-label="Transport"
          class="flex items-center gap-2"
        >
          <button
            type="button"
            disabled
            id="player-back"
            data-act="back"
            aria-label={"Back #{seconds(@seek.back)} seconds"}
            class={control()}
          >
            <.icon name="back-10-mini" />
          </button>

          <button
            type="button"
            disabled
            id="player-play"
            data-act="play"
            aria-label="Play"
            class={accent()}
          >
            <.icon name="hero-play-mini" data-glyph="play" />
            <.icon name="hero-pause-mini" data-glyph="pause" class="hidden" />
          </button>

          <button
            type="button"
            disabled
            id="player-forward"
            data-act="forward"
            aria-label={"Forward #{seconds(@seek.forward)} seconds"}
            class={control()}
          >
            <.icon name="forward-30-mini" />
          </button>
        </div>

        <button
          type="button"
          disabled
          id="player-mute"
          data-act="mute"
          aria-label="Mute"
          aria-pressed="false"
          class={["group", control()]}
        >
          <%!-- A.8.3's separate indicator, carried by the glyph because a pressed state
                drawn in colour is the system's for both states under forced colours. --%>
          <.icon name="hero-speaker-wave-mini" class="group-aria-pressed:hidden" />
          <.icon name="hero-speaker-x-mark-mini" class="hidden group-aria-pressed:block" />
        </button>

        <label for="player-volume" class="sr-only">Volume</label>
        <input
          type="range"
          id="player-volume"
          min="0"
          max="100"
          step="5"
          value="100"
          disabled
          aria-valuetext="100 per cent"
          class="min-h-target-touch w-24 accent-fill-solid"
        />

        <span class="grow"></span>

        <button
          type="button"
          disabled
          id="player-fullscreen"
          data-act="fullscreen"
          class={[
            "min-h-target-touch shrink-0 rounded-md px-4 text-body-sm",
            "bg-fill-subtle hover:bg-fill-subtle-strong text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)]",
            "border-border-component hover:border-border-component-strong",
            "disabled:text-on-surface-muted disabled:opacity-100"
          ]}
        >
          Full screen
        </button>
      </div>
    </div>
    """
  end

  @doc """
  The files a holding is played from, in order, as a hook reads them: where each is served
  from and how long it runs.
  """
  @spec sources([Playback.part()]) :: String.t()
  def sources(parts) do
    Jason.encode!(
      for part <- parts do
        %{src: ~p"/assets/#{part.asset_id}/content", duration_ms: part.duration_ms}
      end
    )
  end

  @doc """
  Where each chapter begins, as a share of the whole.

  Nothing is placed against a length nobody recorded, since that would be a position
  this deployment invented.
  """
  @spec marks([map()], non_neg_integer() | nil) :: [float()]
  def marks(_chapters, nil), do: []
  def marks(_chapters, 0), do: []

  def marks(chapters, extent) do
    for %{"start_ms" => start} <- chapters,
        start > 0,
        start < extent,
        do: Float.round(start / extent * 100, 3)
  end

  @doc """
  A length said the way the client says it, so the two drawings agree.

  Hours where there are hours: a reading of three hours said in minutes alone is a
  figure nobody reads as a time.
  """
  @spec clock(non_neg_integer() | nil) :: String.t()
  def clock(nil), do: "--:--"

  def clock(milliseconds) do
    total = div(milliseconds, 1000)
    minutes = rem(div(total, 60), 60)
    seconds = rem(total, 60)

    case div(total, 3600) do
      0 -> "#{minutes}:#{pad(seconds)}"
      hours -> "#{hours}:#{pad(minutes)}:#{pad(seconds)}"
    end
  end

  defp pad(figure), do: figure |> to_string() |> String.pad_leading(2, "0")

  @doc """
  A length said in words, for where it is heard rather than read: "1 hour 12 minutes 40
  seconds". A clock's figures are announced as figures, and "1:12:40" heard is not a time.
  Said the way the client says it, so a render and a patch agree.
  """
  @spec in_words(non_neg_integer()) :: String.t()
  def in_words(milliseconds) do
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

  defp seconds(milliseconds), do: div(milliseconds, 1000)

  defp spoken(position, nil), do: "#{in_words(position)}, of a length not recorded"
  defp spoken(position, extent), do: "#{in_words(position)} of #{in_words(extent)}"

  defp control do
    [
      "min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center",
      "rounded-md text-on-surface-muted disabled:opacity-100"
    ]
  end

  defp accent do
    [
      "min-h-target-touch min-w-target-touch flex shrink-0 items-center justify-center",
      "rounded-md bg-fill-subtle text-on-surface-muted disabled:opacity-100"
    ]
  end
end
