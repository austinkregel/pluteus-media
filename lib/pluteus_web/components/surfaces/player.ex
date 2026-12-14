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
  alias Pluteus.Languages
  alias Pluteus.Playback
  alias Pluteus.Playback.Subtitles
  alias Pluteus.Presentation.Geometry
  alias Pluteus.Presentation.Registry, as: Profiles
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Native
  alias PluteusWeb.NextMember
  alias PluteusWeb.Settings
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  attr :work, :map, required: true
  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :playable, :any, required: true
  attr :carries, :map, required: true, doc: "what the medium carries, from `Playback.medium/1`"
  attr :chosen, :map, required: true

  attr :subtitles, :map,
    required: true,
    doc: "the subtitle `tracks`, the one `in_use`, and whether it is `shown` and why"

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
          <%!-- The element that goes full screen: the picture, its controls and the offer. --%>
          <div
            id="player-stage"
            class={[
              "flex min-w-0 flex-col gap-3",
              "[&:fullscreen]:justify-center [&:fullscreen]:bg-surface-base"
            ]}
          >
            <.picture
              playable={@playable}
              reserved={@reserved}
              name={@name}
              poster={@poster}
              subtitles={@subtitles}
              preferences={@preferences}
            />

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

              <%!-- The controls are `phx-update="ignore"`. Keyed by what they play, the next
                    episode's are sent whole; unkeyed, LiveView sends only what differs from
                    the last episode's and the rest of the new element is empty. --%>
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
                marks={Medium.marks(@carries.chapters, @extent)}
                trickplay={@trickplay}
                subtitles={toggled(@subtitles)}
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

        <.beside
          carries={@carries}
          chosen={@chosen}
          subtitles={@subtitles}
          preferences={@preferences}
        />
      </div>
    </div>
    """
  end

  # Where the medium opens and which device that position came from, with a way back to the
  # beginning. Where this browser had got further, the position is a move backwards, which
  # §13.3 requires a surface to state: the further position is given with a way to it.
  attr :res, :string, required: true
  attr :stopped, :map, required: true
  attr :extent, :any, required: true

  defp resuming(assigns) do
    ~H"""
    <div id="player-resume" class="flex flex-wrap items-center gap-x-4 gap-y-2">
      <%!-- `phx-no-format`: a line break beside the position renders as a space before the
            comma that follows it. --%>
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

  defp sent_to(res, position),
    do: JS.dispatch("player:go", to: "#player-transport-#{res}", detail: %{to: position})

  defp on(:this), do: "on this browser"
  defp on(label), do: "on #{label}"

  attr :playable, :any, required: true
  attr :reserved, :any, required: true
  attr :name, :string, required: true
  attr :poster, :string, default: nil
  attr :subtitles, :map, required: true
  attr :preferences, :map, required: true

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
    assigns =
      assign(
        assigns,
        :track,
        if(match?(%{state: {:held, _cues}}, assigns.subtitles.in_use),
          do: assigns.subtitles.in_use
        )
      )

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
      <%!-- The poster is §11.3's key frame, absent where none is derived. The controls' hook
            gives the element its source, which depends on where in the holding it opens. --%>
      <video
        id="player-medium"
        preload="metadata"
        aria-label={@name}
        poster={@poster}
        class="size-full"
      >
        <track
          :if={@track}
          id={cue_track(@track)}
          kind="subtitles"
          src={cues_at(@track)}
          srclang={if @track.language, do: Languages.canonical(@track.language), else: "und"}
          label={named(@track)}
        />
      </video>

      <%!-- The cues, drawn by the Captions hook in the person's settings and on the dark
            ramp in every theme. --%>
      <div
        id="player-captions-shown"
        phx-hook="Captions"
        data-medium="player-medium"
        data-source={first_source(@playable)}
        data-track={@track && cue_track(@track)}
        data-shown={to_string(match?({:shown, _why}, @subtitles.shown))}
        data-ink={ink(@preferences)}
        data-reading-theme="dark"
        class="pointer-events-none absolute inset-0"
        style={"--caption-size: calc(max(0.875rem, 5cqh) * #{@preferences["caption_size"]} / 100)"}
      >
        <div
          id="player-captions-cues"
          phx-update="ignore"
          class={[
            "absolute overflow-hidden text-center leading-tight whitespace-pre-line",
            "text-on-surface-strong [container-type:size]"
          ]}
        >
          <div data-cues="top" class="absolute inset-x-[4%] top-[4%] flex flex-col items-center">
          </div>
          <div
            data-cues="bottom"
            class="absolute inset-x-[4%] flex flex-col-reverse items-center"
          >
          </div>
          <div data-cues="placed"></div>
        </div>
      </div>
    </div>
    """
  end

  defp cue_track(track), do: "player-cues-#{track.key}"

  defp cues_at(track) do
    profile = Map.fetch!(Profiles.text_track(), "name")

    "/#{Native.paths()[:manifestation]}/#{track.subject}/presentation/#{profile}/#{track.ordinal}"
  end

  defp first_source(playable), do: ~p"/assets/#{first_part(playable).asset_id}/content"

  # How the glyphs of a caption are drawn (§17.4). The edge separates a glyph from the
  # picture, so it is drawn only where the ground does not already.
  defp ink(preferences) do
    ground = preferences["caption_ground"]

    Enum.join(
      [
        "inline-block max-w-full px-[0.4em] py-[0.1em] [font-size:var(--caption-size)]",
        "[unicode-bidi:plaintext] [overflow-wrap:anywhere]",
        face(preferences["caption_face"]),
        ground(ground),
        if(ground == "solid", do: "", else: edge(preferences["caption_edge"]))
      ],
      " "
    )
  end

  defp face("sans"), do: "font-sans"
  defp face("serif"), do: "font-serif"
  defp face("mono"), do: "font-mono"

  defp ground("solid"), do: "bg-surface-base"
  defp ground("translucent"), do: "bg-surface-base/75"
  defp ground("none"), do: ""

  defp edge("none"), do: ""

  defp edge("outline"),
    do:
      "[paint-order:stroke_fill] [-webkit-text-stroke:0.14em_var(--sys-color-surface-base)] " <>
        "[stroke-linejoin:round]"

  defp edge("shadow"),
    do:
      "[text-shadow:0_0.05em_0.15em_var(--sys-color-surface-base),0_0_0.3em_var(--sys-color-surface-base)]"

  # What the transport's subtitles button does: turn them off, turn them on, or nothing,
  # where there are none to show.
  defp toggled(%{in_use: nil}), do: "none"
  defp toggled(%{shown: {shown, _why}}), do: Atom.to_string(shown)

  # The stored bytes, under the media type they are served as. Whether the browser plays
  # them is known only where it reports a failure, so nothing is claimed about it.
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

  # The bytes are held and this browser will not play them, which stays on the surface for
  # as long as the holding is open.
  attr :refusal, :map, required: true

  defp stopped(assigns) do
    ~H"""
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

  attr :carries, :map, required: true
  attr :chosen, :map, required: true
  attr :subtitles, :map, required: true
  attr :preferences, :map, required: true

  defp beside(assigns) do
    assigns =
      assign(assigns,
        captions: Settings.keys(:captions),
        said: shown_said(assigns.subtitles, assigns.preferences)
      )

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
      <%!-- §12.2's three states are kept apart: whether subtitles are shown, which
            subtitle track is chosen, and which audio track is chosen. Whether subtitles
            are shown is a setting of this principal's and outlives the holding
            (§14.5). --%>
      <section id="player-shown" aria-labelledby="player-shown-heading">
        <h2
          id="player-shown-heading"
          class="mb-2 text-caption uppercase tracking-wide text-on-surface-muted"
        >
          Subtitles are shown
        </h2>
        <div class="flex flex-col gap-4">
          <div class="flex flex-col gap-2">
            <Settings.control
              key="subtitle_visibility"
              value={@preferences["subtitle_visibility"]}
              prefix="subtitle_"
            />
            <p :if={@said} id="player-shown-said" class="text-body-sm text-on-surface-muted">
              {@said}
            </p>
          </div>
          <Settings.control
            key="subtitle_language"
            value={@preferences["subtitle_language"]}
            prefix="subtitle_"
          />
        </div>
      </section>

      <.choice
        id="player-subtitles"
        kind="subtitle"
        heading="Subtitles"
        options={Enum.map(@subtitles.tracks, &option/1)}
        chosen={@subtitles.in_use && @subtitles.in_use.key}
      />

      <.choice
        id="player-audio"
        kind="audio"
        heading="Audio"
        options={Enum.map(@carries.audio, &option/1)}
        chosen={@chosen.audio || default(@carries.audio)}
      />

      <%!-- §17.4: caption presentation is adjustable and kept per principal. --%>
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
  attr :options, :list, required: true
  attr :chosen, :any, required: true

  # A.9.3: a track is a value, so the tracks are a listbox and each one an option rather
  # than a button. The heading names the list, and nothing else does, so a screen reader
  # meets "Audio" once.
  #
  # The track in use is drawn as chosen, whether or not a person chose it. The list is one
  # tab stop, on the chosen option or else the first, and the Listbox hook moves it with
  # focus.
  defp choice(assigns) do
    assigns = assign(assigns, :stop, assigns.chosen || first_key(assigns.options))

    ~H"""
    <section id={@id}>
      <h2 id={"#{@id}-heading"} class="text-caption uppercase tracking-wide text-on-surface-muted">
        {@heading}
      </h2>

      <p :if={@options == []} class="mt-2 text-body-sm text-on-surface-muted">None held.</p>

      <ul
        :if={@options != []}
        id={"#{@id}-options"}
        role="listbox"
        aria-labelledby={"#{@id}-heading"}
        phx-hook="Listbox"
        class="mt-2 flex flex-col gap-1"
      >
        <li
          :for={option <- @options}
          id={"#{@id}-#{option.key}"}
          role="option"
          aria-selected={to_string(option.key == @chosen)}
          aria-disabled={option.unusable? && "true"}
          tabindex={if option.key == @stop, do: "0", else: "-1"}
          phx-click={!option.unusable? && "choose-track"}
          phx-value-kind={@kind}
          phx-value-key={option.key}
          class={[
            "flex min-h-target-touch w-full cursor-default items-center gap-2 rounded-md px-3 py-1",
            !option.unusable? && "hover:bg-fill-subtle-strong",
            option.key == @chosen && "bg-fill-subtle"
          ]}
        >
          <span class="flex min-w-0 grow flex-col">
            <span class={[
              "text-body-sm",
              if(option.unusable?, do: "text-on-surface-muted", else: "text-on-surface-strong")
            ]}>
              {option.named}
            </span>
            <span class="text-caption wrap-anywhere text-on-surface-muted">{option.described}</span>
          </span>
          <.icon
            :if={option.key == @chosen}
            name="hero-check-circle-mini"
            class="shrink-0 text-on-surface-strong"
          />
        </li>
      </ul>
    </section>
    """
  end

  defp first_key([]), do: nil
  defp first_key([option | _rest]), do: option.key

  # A subtitle track, or an audio one, as an option of its list.
  defp option(%{state: _cues} = track) do
    %{
      key: track.key,
      named: named(track),
      described: described(track),
      unusable?: not Subtitles.showable?(track)
    }
  end

  defp option(%{kind: "audio"} = track) do
    %{
      key: Integer.to_string(track.index),
      named: named(track),
      described: described(track),
      unusable?: false
    }
  end

  # The audio track in use until a person chooses: the one the container marks default.
  defp default(tracks) do
    case Enum.find(tracks, & &1.default?) do
      nil -> nil
      track -> Integer.to_string(track.index)
    end
  end

  # What the switch comes to for this holding: why subtitles are shown or are not, where the
  # switch itself does not say it.
  defp shown_said(%{shown: {:hidden, :off}}, _preferences), do: nil
  defp shown_said(%{shown: {:hidden, :nothing}, tracks: []}, _preferences), do: nil

  defp shown_said(%{shown: {:hidden, :nothing}} = subtitles, preferences) do
    language = preferences["subtitle_language"]

    if Enum.any?(subtitles.tracks, &Subtitles.showable?/1),
      do: "None are shown, because none here are in #{Languages.name(language)}.",
      else: "None are shown, because none here can be."
  end

  defp shown_said(%{shown: {:hidden, :unknown}}, _preferences),
    do: "None are shown, because nothing records which language the audio is in."

  defp shown_said(%{shown: {:hidden, :familiar}, audio: audio}, _preferences),
    do: "None are shown, because the audio is in #{Languages.name(audio)}."

  defp shown_said(%{in_use: %{state: :unread}}, _preferences),
    do: "They are shown once they have been read from the file."

  defp shown_said(%{shown: {:shown, :foreign}, audio: audio}, _preferences),
    do: "They are shown, because the audio is in #{Languages.name(audio)}."

  defp shown_said(%{shown: {:shown, :on}}, _preferences), do: nil

  # §17.4: the language, then the kind of track: the classification a subtitle track's
  # flags establish, or what an audio track's flags say it is.
  defp named(%{state: _cues} = track) do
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
  defp spoken(%{language: language}), do: Languages.name(language)

  # The title tells apart two tracks in one language, as does the count of lines: a track
  # of signs has few. An audio track's codec is named in the household's words (§8.5).
  defp described(%{state: state} = track) do
    [
      track.title && Words.isolated(track.title),
      track.file && Words.isolated(track.file),
      read(state),
      track.default? && "the default track"
    ]
    |> Enum.reject(&(&1 in [nil, false]))
    |> Enum.join(" · ")
  end

  defp described(%{kind: "audio"} = track) do
    [
      track.title && Words.isolated(track.title),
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

  defp read({:held, 1}), do: "1 line"
  defp read({:held, cues}), do: "#{Words.figures(cues)} lines"
  defp read(:unread), do: "being read from the file"
  defp read(:failed), do: "could not be read from the file"
  defp read(:pictures), do: "image-based, so it cannot be searched or shown here"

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

  Codes 1 to 4 are the ones a media element defines. Any other says only that it stopped.
  """
  @spec refusal(integer() | nil) :: String.t()
  def refusal(1), do: "Playing this was stopped before it finished."
  def refusal(2), do: "The bytes stopped arriving part way through."
  def refusal(3), do: "This browser could not decode what was sent."
  def refusal(4), do: "This browser does not play what this is held as."

  def refusal(_undefined), do: "This browser stopped playing it."
end
