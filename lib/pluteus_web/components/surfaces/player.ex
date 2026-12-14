defmodule PluteusWeb.Surfaces.Player do
  @moduledoc """
  The player: the surface a film, a television episode and a home video are presented on
  ([spec-10] §12.1).

  The picture is the page, and beside it the choices §12.2 keeps apart — which audio
  track and which subtitle track. They are separate states, so turning subtitles off
  does not forget which one was chosen.

  §11.2 has the box reserved at the ratio the bytes were measured at, and §20's assumed
  one for the category where nothing has probed them, rather than collapsing to zero
  and growing when the first frame decodes.
  """

  use PluteusWeb, :html

  alias Pluteus.Ingest.Registry
  alias Pluteus.Playback
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.NextMember
  alias PluteusWeb.Settings
  alias PluteusWeb.Surfaces.Medium

  attr :work, :map, required: true
  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :playable, :any, required: true
  attr :chosen, :map, required: true
  attr :preferences, :map, required: true
  attr :refusal, :any, default: nil
  attr :trickplay, :any, default: nil
  attr :made, :list, default: []
  attr :alternatives, :map, default: nil
  attr :poster, :string, default: nil

  attr :res, :string,
    default: nil,
    doc: "the manifestation being played, which a position is reported against"

  attr :kept?, :boolean,
    required: true,
    doc: "whether this browser is a device a position can be kept for"

  attr :stopped, :map, default: nil, doc: "where this person stopped, from `Events.Stopped`"
  attr :starting?, :boolean, default: false, doc: "whether a person asked for it to play"
  attr :waiting, :string, default: nil, doc: "why the browser did not start playing"
  attr :offering, :map, default: nil, doc: "the next member being offered, or nil"
  attr :offer_seconds, :integer, default: nil

  def surface(assigns) do
    assigns =
      assigns
      |> assign(:reserved, reserved(assigns.playable, assigns.category))
      |> assign(:streams, streams(assigns.playable))
      |> assign(:extent, extent(assigns.playable))

    assigns = assign(assigns, :said, said(assigns.made, assigns.extent))

    ~H"""
    <div class="flex w-full flex-1 flex-col">
      <Medium.band
        name={@name}
        category={@category}
        said={@said}
        alternatives={@alternatives}
        about={~p"/works/#{@work.id}"}
      />

      <div class="flex flex-1 flex-col lg:flex-row">
        <div class="flex min-w-0 flex-1 flex-col gap-3 p-4 sm:p-6">
          <%!-- What goes full screen: the picture with its controls and the offer over it,
                since a picture alone leaves a person nothing to pause it with. --%>
          <div
            id="player-stage"
            class={[
              "flex min-w-0 flex-col gap-3",
              "[&:fullscreen]:justify-center [&:fullscreen]:bg-surface-base"
            ]}
          >
            <.picture playable={@playable} reserved={@reserved} name={@name} poster={@poster} />

            <div class={[
              "flex flex-col gap-3",
              "in-[:fullscreen]:absolute in-[:fullscreen]:inset-x-0 in-[:fullscreen]:bottom-0",
              "in-[:fullscreen]:p-4"
            ]}>
              <NextMember.offer
                :if={@offering}
                id="player-offer"
                name={@offering.name}
                seconds={@offer_seconds}
                missing={@offering.missing}
                take="offer-take"
                cancel="offer-cancel"
              />

              <%!-- Keyed by what it plays, so the next episode's controls are sent whole. They
                    hold their own elements and no patch reaches inside them, so a patch
                    sending only what differs from the last episode's would leave the rest of
                    the new ones empty. --%>
              <Medium.controls
                :for={res <- if(match?({:ok, _ready}, @playable), do: [@res], else: [])}
                :key={res}
                medium="player-medium"
                res={res}
                parts={elem(@playable, 1).parts}
                from={elem(@playable, 1).from_ms}
                to={elem(@playable, 1).to_ms}
                at={if @stopped, do: @stopped.position, else: 0}
                starting?={@starting?}
                extent={@extent}
                marks={Medium.marks(@streams.chapters, @extent)}
                trickplay={@trickplay}
              />
            </div>
          </div>

          <p
            :if={@waiting}
            id="player-waiting"
            role="status"
            class="text-body-sm text-on-surface-strong"
          >
            {@waiting}
          </p>

          <.resuming
            :if={@stopped && match?({:ok, _ready}, @playable)}
            res={@res}
            stopped={@stopped}
            extent={@extent}
          />

          <p
            :if={!@kept? && match?({:ok, _ready}, @playable)}
            id="player-unkept"
            class="text-body-sm text-on-surface-muted"
          >
            This browser is not one of your devices, so where you stop is not kept.
          </p>

          <.delivery :if={match?({:ok, _ready}, @playable)} playable={@playable} />
          <.stopped :if={@refusal} refusal={@refusal} />
        </div>

        <.beside streams={@streams} chosen={@chosen} preferences={@preferences} />
      </div>
    </div>
    """
  end

  # The medium opens where the person stopped, so play carries on from there. What this says
  # is where that is and which device it came from, and beside it the beginning. Where this
  # browser was further on than the device it came from, opening there goes backwards, which
  # §13.3 has said rather than done silently, and the further place is one press away.
  attr :res, :string, required: true
  attr :stopped, :map, required: true
  attr :extent, :any, required: true

  defp resuming(assigns) do
    ~H"""
    <div id="player-resume" class="flex flex-wrap items-center gap-x-4 gap-y-2">
      <%!-- Written compactly and kept from the formatter: a line break beside the position is
            a space before the comma that follows it. --%>
      <p
        id="player-resume-said"
        class="text-body-sm text-on-surface-muted"
        phx-no-format
      >You stopped at <span class="font-mono text-on-surface-strong">{Medium.clock(@stopped.position)}</span>, on {Calendar.strftime(@stopped.at, "%-d %B %Y")} {on(@stopped.on)}<span :if={@extent}> · <span class="font-mono text-on-surface-strong">{Medium.clock(max(@extent - @stopped.position, 0))}</span> left</span><span :if={@stopped.was_at}>. This browser had reached <span class="font-mono text-on-surface-strong">{Medium.clock(@stopped.was_at)}</span></span></p>

      <.button
        :if={@stopped.was_at}
        type="button"
        id="player-further"
        phx-click={sent_to(@res, @stopped.was_at)}
        aria-label={"Go to #{Medium.in_words(@stopped.was_at)}"}
        variant="subtle"
      >
        Go there
      </.button>

      <.button
        type="button"
        id="player-from-start"
        phx-click={sent_to(@res, 0)}
        variant="subtle"
      >
        From the beginning
      </.button>
    </div>
    """
  end

  # The element is where the position is, so the hook holding it is told where to go.
  defp sent_to(res, position),
    do: JS.dispatch("player:go", to: "#player-transport-#{res}", detail: %{to: position})

  defp on(:this), do: "on this browser"
  defp on(label), do: "on #{label}"

  attr :playable, :any, required: true
  attr :reserved, :any, required: true
  attr :name, :string, required: true
  attr :poster, :string, default: nil

  defp picture(%{playable: {:error, _refusal}} = assigns) do
    ~H"""
    <div
      id="player-refusal"
      class={[
        "flex items-center justify-center rounded-md p-10",
        "border-[length:var(--sys-border-width-component)] border-border-strong",
        "bg-surface-raised"
      ]}
      style={box(@reserved)}
    >
      <p class="max-w-measure text-body-md text-on-surface-muted">
        {Playback.why(elem(@playable, 1))}
      </p>
    </div>
    """
  end

  defp picture(assigns) do
    ~H"""
    <div
      id="player-picture"
      class={[
        "relative w-full overflow-hidden rounded-md",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-base",
        "in-[:fullscreen]:aspect-auto! in-[:fullscreen]:h-full in-[:fullscreen]:border-0"
      ]}
      style={box(@reserved)}
    >
      <%!-- §11.3's key frame stands in the picture until the medium plays, so the
            surface shows what the holding looks like before anybody presses anything.
            Absent where none is derived yet: the element then shows what it decodes.

            The controls' hook gives the element its source, since which file that is
            follows from where in the holding it opens. --%>
      <video
        id="player-medium"
        preload="metadata"
        aria-label={@name}
        poster={@poster}
        class="size-full"
      >
      </video>
    </div>
    """
  end

  # What was handed to the client, which is all this deployment can state: the stored
  # bytes under the media type they are served as. Whether the browser then plays them is
  # the browser's answer and arrives as a failure or not at all, so saying so here would
  # be asserting an outcome nothing has established.
  attr :playable, :any, required: true

  defp delivery(assigns) do
    served = Registry.name_of_media_type(first_part(assigns.playable).media_type)

    assigns = assign(assigns, :served, served)

    ~H"""
    <p id="player-delivery" class="text-caption text-on-surface-muted">
      Served as held · {@served}
    </p>
    """
  end

  # The holding was served and the browser stopped. It is on this surface rather than in
  # a flash that goes away, because it is a fact about this holding on this device: the
  # bytes are held and this browser will not play them.
  attr :refusal, :map, required: true

  defp stopped(assigns) do
    ~H"""
    <%!-- A.9.3 reserves an alert for playback failing, and this is that. --%>
    <div
      id="player-stopped"
      role="alert"
      class={[
        "flex flex-col gap-1 rounded-md px-4 py-3",
        "border-[length:var(--sys-border-width-component)] border-border-strong",
        "bg-surface-raised"
      ]}
    >
      <p class="text-body-md text-on-surface-strong">{@refusal.said}</p>
      <p :if={@refusal.detail != ""} class="font-mono text-caption text-on-surface-muted">
        {@refusal.detail}
      </p>
    </div>
    """
  end

  attr :streams, :map, required: true
  attr :chosen, :map, required: true
  attr :preferences, :map, required: true

  defp beside(assigns) do
    assigns = assign(assigns, :captions, Settings.keys(:captions))

    ~H"""
    <aside
      id="player-tracks"
      aria-label="Audio and subtitles"
      class={[
        "flex w-full shrink-0 flex-col gap-6 rounded-md p-4 lg:w-88",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-raised"
      ]}
    >
      <%!-- §12.2's three states, kept apart: whether subtitles are shown at all is not
            which one is chosen, and neither is which audio is playing. Turning them off
            is a setting of this principal's that outlives the holding, which is why it
            is held where §14.5 holds the rest of them. --%>
      <section id="player-shown" aria-labelledby="player-shown-heading">
        <h2
          id="player-shown-heading"
          class="mb-2 text-caption uppercase tracking-wide text-on-surface-muted"
        >
          Subtitles are shown
        </h2>
        <Settings.control
          key="subtitle_visibility"
          value={@preferences["subtitle_visibility"]}
          prefix="subtitle_"
        />
      </section>

      <.choice
        id="player-subtitles"
        kind="subtitle"
        heading="Subtitles"
        tracks={@streams.subtitle}
        chosen={@chosen.subtitle}
      />

      <.choice
        id="player-audio"
        kind="audio"
        heading="Audio"
        tracks={@streams.audio}
        chosen={@chosen.audio}
      />

      <%!-- §17.4: a caption's presentation is adjustable and persisted per principal. It
            names no property of it, so these four are the ones this deployment draws and
            §20 is where their values live. --%>
      <section id="player-captions" aria-labelledby="player-captions-heading">
        <h2
          id="player-captions-heading"
          class="mb-2 text-caption uppercase tracking-wide text-on-surface-muted"
        >
          Caption appearance
        </h2>
        <div class="flex flex-col gap-4">
          <Settings.control
            :for={key <- @captions}
            key={key}
            value={@preferences[key]}
            prefix="caption_"
          />
        </div>
      </section>
    </aside>
    """
  end

  attr :id, :string, required: true
  attr :kind, :string, required: true
  attr :heading, :string, required: true
  attr :tracks, :list, required: true
  attr :chosen, :any, required: true

  # A.9.3: a track is a value, so the tracks are a listbox and each one an option rather
  # than a button. The heading names the list, and nothing else does, so a screen reader
  # meets "Audio" once.
  #
  # A.8.3: a state that exists is marked. Until a person chooses, the track in use is the
  # one the container marks default, so that one is drawn as chosen; where none is marked,
  # nothing is. The list is one tab stop, on the chosen option or else the first, and the
  # Listbox hook moves it with focus.
  defp choice(assigns) do
    chosen = assigns.chosen || default_index(assigns.tracks)

    assigns =
      assigns
      |> assign(:chosen, chosen)
      |> assign(:stop, chosen || first_index(assigns.tracks))

    ~H"""
    <section id={@id}>
      <h2 id={"#{@id}-heading"} class="text-caption uppercase tracking-wide text-on-surface-muted">
        {@heading}
      </h2>

      <p :if={@tracks == []} class="mt-2 text-body-sm text-on-surface-muted">None held.</p>

      <ul
        :if={@tracks != []}
        id={"#{@id}-options"}
        role="listbox"
        aria-labelledby={"#{@id}-heading"}
        phx-hook="Listbox"
        class="mt-2 flex flex-col gap-1"
      >
        <li
          :for={track <- @tracks}
          id={"#{@id}-#{track.index}"}
          role="option"
          aria-selected={to_string(track.index == @chosen)}
          tabindex={if track.index == @stop, do: "0", else: "-1"}
          phx-click="choose-track"
          phx-value-kind={@kind}
          phx-value-index={track.index}
          class={[
            "flex min-h-target-touch w-full cursor-default items-center gap-2 rounded-md px-3 py-1",
            "hover:bg-fill-subtle-strong",
            track.index == @chosen && "bg-fill-subtle"
          ]}
        >
          <span class="flex min-w-0 grow flex-col">
            <span class="truncate text-body-sm text-on-surface-strong">{named(track)}</span>
            <span class="truncate text-caption text-on-surface-muted">{described(track)}</span>
          </span>
          <.icon
            :if={track.index == @chosen}
            name="hero-check-circle-mini"
            class="shrink-0 text-on-surface-strong"
          />
        </li>
      </ul>
    </section>
    """
  end

  defp first_index([]), do: nil
  defp first_index([track | _rest]), do: track.index

  defp default_index(tracks) do
    case Enum.find(tracks, & &1.default?) do
      nil -> nil
      track -> track.index
    end
  end

  # §17.4: the language, and beside it what kind of track it is — the classification a
  # subtitle track's flags establish, and what an audio track's flags say it is — since
  # one language label covers different products.
  defp named(%{kind: "subtitle"} = track) do
    Enum.join(
      [
        spoken(track)
        | Enum.map(
            Surfaces.classifications_of(track.disposition),
            &Surfaces.classification_name/1
          )
      ],
      " · "
    )
  end

  defp named(%{kind: "audio"} = track),
    do: Enum.join([spoken(track) | Surfaces.audio_kinds_of(track.disposition)], " · ")

  # A language nothing recorded is said as that rather than guessed from the file's
  # order: spec-01 §7.2 forbids inferring one.
  defp spoken(%{language: nil}), do: "A language nothing recorded"
  defp spoken(%{language: language}), do: language

  # A subtitle track of pictures cannot be searched or restyled, which is the thing a
  # person choosing it needs to know of its codec; an audio track's codec is said in the
  # household's words for it (§8.5).
  defp described(%{kind: "subtitle"} = track) do
    [
      Surfaces.image_subtitle?(track.codec) && "Image-based — cannot be searched",
      track.default? && "the default track"
    ]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join(" · ")
  end

  defp described(%{kind: "audio"} = track) do
    [
      Surfaces.audio_codec_name(track.codec),
      track.channel_layout,
      track.default? && "the default track"
    ]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join(" · ")
  end

  defp reserved({:ok, %{parts: [part | _rest]}}, category) do
    Geometry.reserve(Geometry.for_res([part.asset_id])[part.asset_id], category)
  end

  defp reserved({:error, _refusal}, category) do
    Geometry.reserve(nil, category)
  end

  defp streams({:ok, playable}), do: Playback.medium(playable)
  defp streams({:error, _refusal}), do: %{audio: [], subtitle: [], chapters: []}

  # The end of the region where the holding is carried by part of a larger medium, and
  # of the whole otherwise.
  defp extent({:error, _refusal}), do: nil
  defp extent({:ok, %{to_ms: to, from_ms: from}}) when is_integer(to), do: to - from

  defp extent({:ok, %{parts: parts}}) do
    durations = Enum.map(parts, & &1.duration_ms)

    if Enum.any?(durations, &is_nil/1), do: nil, else: Enum.sum(durations)
  end

  # The line beneath the name: who made it and when, as the surface was handed them, then
  # how long it runs where that is recorded.
  defp said(made, nil), do: made
  defp said(made, extent), do: made ++ [Medium.clock(extent)]

  # A category §20 reserves nothing for leaves the box to the medium.
  defp box(nil), do: nil
  defp box(ratio), do: "aspect-ratio: #{ratio}"

  defp first_part({:ok, %{parts: [part | _rest]}}), do: part

  @doc """
  What a media element's own error code says, in words.

  The four are the element's whole vocabulary, so a code outside them is something this
  deployment has not met and is said as that rather than as nothing. The words are here
  because the code is the model's and §8.5 keeps that off a surface.
  """
  @spec refusal(integer() | nil) :: String.t()
  def refusal(1), do: "Playing this was stopped before it finished."
  def refusal(2), do: "The bytes stopped arriving part way through."
  def refusal(3), do: "This browser could not decode what was sent."
  def refusal(4), do: "This browser does not play what this is held as."

  def refusal(_unmet),
    do: "This browser stopped playing it, and said why in a way nothing here reads."
end
