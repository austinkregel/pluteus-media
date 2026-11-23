defmodule PluteusWeb.Surfaces.Music do
  @moduledoc """
  The transport and its queue: the surface a recording and an album are presented on
  ([spec-10] §12.1).

  A release is drawn as §8.4's bands in their order — what it is and who made it, what
  can be done with it, the cover, the facts, the tracks, what has been said about it —
  with the cover placed beside the first three by the grid rather than by the document,
  so a reader meets the name before the picture. What plays it is the chrome's own
  transport, which is why audio outlives moving to another surface and a film does not.

  Pressing a track fills the queue from the release and moves it to that track. Playing
  track four of a release carried by one file is a range-limited play of that file, which
  is the address spec-04 §6.4 recorded on the manifestation (§12.2).
  """

  use PluteusWeb, :html

  alias Pluteus.Music.Release
  alias Pluteus.Playback
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Absence
  alias PluteusWeb.Native
  alias PluteusWeb.Surfaces.Medium

  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :queue, :list, required: true
  attr :playing, :any, required: true
  attr :release, :map, default: nil
  attr :alternatives, :map, default: nil
  attr :measured, :map, default: nil
  attr :naming, :boolean, default: false
  attr :named, :any, default: nil

  def surface(%{release: nil} = assigns) do
    ~H"""
    <div class="flex w-full flex-1 flex-col">
      <Medium.band name={@name} category={@category} />

      <div class="mx-auto flex w-full max-w-5xl flex-1 flex-col gap-4 p-4 sm:p-6">
        <.entries entries={@queue} playing={@playing} />
      </div>
    </div>
    """
  end

  def surface(assigns) do
    ~H"""
    <div id="release" class="flex w-full flex-1 flex-col gap-4 px-4 py-6 sm:px-10 sm:py-8">
      <div class={[
        "grid gap-x-8 gap-y-3",
        "[grid-template-areas:'identity'_'medium'_'action'_'facts']",
        "sm:grid-cols-[12rem_minmax(0,1fr)]",
        "sm:[grid-template-areas:'medium_identity'_'medium_action'_'medium_facts']"
      ]}>
        <.identity
          name={@name}
          category={@category}
          release={@release}
          naming={@naming}
          named={@named}
        />
        <.action release={@release} alternatives={@alternatives} />
        <.cover release={@release} name={@name} category={@category} />
        <.facts release={@release} />
      </div>

      <.tracks release={@release} playing={@playing} />

      <.notes
        :if={@release.notes != [] or @measured}
        notes={@release.notes}
        measured={@measured}
        measured_title={@playing && @release.titles[@playing]}
      />
    </div>
    """
  end

  # §8.4's band 1: the kind and how many tracks, the name, and the line of who made it,
  # when, under what label and for how long — each part present only where recorded.
  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :release, :map, required: true
  attr :naming, :boolean, required: true
  attr :named, :any, required: true

  defp identity(assigns) do
    assigns =
      assign(assigns,
        mark: Surfaces.category_icon(assigns.category),
        tracks: assigns.release.tracks,
        line: line(assigns.release),
        stated: stated(assigns.release)
      )

    ~H"""
    <div class="flex min-w-0 flex-col gap-2 [grid-area:identity]">
      <span class="flex items-center gap-2 text-body-md text-on-surface-muted">
        <.icon name={@mark.glyph <> "-mini"} class="text-class-audio" />
        {@mark.one} · {@tracks} {if @tracks == 1, do: "track", else: "tracks"}
      </span>

      <h1 id="release-name" class="text-title-lg font-medium text-on-surface-strong">{@name}</h1>

      <div class="flex flex-wrap items-center gap-x-4 gap-y-2">
        <p
          :if={@release.artists != [] or @line != []}
          id="release-said"
          class="text-body-md text-on-surface-muted"
        >
          <span :for={{artist, at} <- Enum.with_index(@release.artists)}>
            <span :if={at > 0}>, </span>
            <.link
              id={"release-artist-#{artist.id}"}
              navigate={"/#{Native.paths()[artist.kind]}/#{artist.id}"}
              class="text-on-surface-strong underline decoration-border-strong underline-offset-4"
            >
              {artist.name}
            </.link>
          </span>
          <span :for={{part, at} <- Enum.with_index(@line)}>
            <span :if={at > 0 or @release.artists != []}> · </span>{part}
          </span>
        </p>

        <button
          :if={!@naming}
          type="button"
          id="release-not-right"
          phx-click="name-it"
          aria-label="Not right? Give this release the name it should have"
          class={[
            "min-h-target-touch shrink-0 rounded-md px-3 text-body-sm text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)] border-border-strong",
            "hover:bg-fill-subtle-strong"
          ]}
        >
          Not right?
        </button>
      </div>

      <%!-- §15.3: where what the line says came from. spec-04 reads a release's date and
            label from its files' tags and from nothing else, so that is said where either
            is shown. --%>
      <p :if={@stated} id="release-stated" class="text-body-sm text-on-surface-muted">
        {@stated}
      </p>

      <.form
        :if={@naming}
        for={%{}}
        as={:naming}
        id="release-naming"
        phx-submit="rename"
        class="flex flex-wrap items-end gap-3"
      >
        <label class="flex min-w-0 grow flex-col gap-1 text-body-sm text-on-surface-muted">
          The name this release should have
          <input
            type="text"
            name="name"
            value={@name}
            required
            phx-mounted={JS.focus()}
            class={[
              "min-h-target-touch rounded-md bg-fill-subtle px-3 text-body-md text-on-surface-strong",
              "border-[length:var(--sys-border-width-component)] border-border-strong"
            ]}
          />
        </label>
        <button
          type="submit"
          id="release-name-it"
          class={[
            "min-h-target-touch rounded-md bg-fill-subtle px-4 text-body-md text-on-surface-strong",
            "border-[length:var(--sys-border-width-component)] border-border-strong hover:bg-fill-subtle-strong"
          ]}
        >
          Name it
        </button>
        <button
          type="button"
          id="release-keep-name"
          phx-click="leave-name"
          class="min-h-target-touch rounded-md px-4 text-body-md text-on-surface-strong hover:bg-fill-subtle-strong"
        >
          Keep the name it has
        </button>
      </.form>

      <p :if={@named} id="release-named" class="text-body-sm text-on-surface-muted">{@named}</p>
    </div>
    """
  end

  # When it was issued, who issued it, and how long it runs where every track's length is
  # known.
  defp line(release) do
    labels = if release.issuers != [], do: Enum.join(release.issuers, " / ")

    Enum.reject(
      [release.issued, labels, release.length_ms && Medium.clock(release.length_ms)],
      &is_nil/1
    )
  end

  defp stated(%{issued: nil, issuers: []}), do: nil
  defp stated(%{issued: nil}), do: "Label as the files' tags state it"
  defp stated(%{issuers: []}), do: "Date as the files' tags state it"
  defp stated(_both), do: "Date and label as the files' tags state them"

  # §8.4's band 2: the primary action, putting it in the queue instead, the door to the
  # other versions with their count (§8.1), and what the household knows of the bytes
  # (§16.2).
  attr :release, :map, required: true
  attr :alternatives, :map, required: true

  defp action(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-3 [grid-area:action]">
      <%!-- §12.1, §17.2: a release with nothing to play has no Play, and each track says
            why in its own row. --%>
      <button
        :if={first_index(@release)}
        type="button"
        id="release-play"
        phx-click="play-entry"
        phx-value-index={first_index(@release)}
        class={[
          "inline-flex min-h-target-touch items-center gap-2 rounded-md px-6",
          "bg-class-audio text-body-md text-on-class forced-color-adjust-none"
        ]}
      >
        <.icon name="hero-play-mini" /> Play
      </button>

      <button
        :if={first_index(@release)}
        type="button"
        id="release-queue"
        phx-click="queue-release"
        class={[
          "inline-flex min-h-target-touch items-center gap-2 rounded-md px-4",
          "border-[length:var(--sys-border-width-component)] border-border-strong",
          "text-body-md text-on-surface-strong hover:bg-fill-subtle-strong"
        ]}
      >
        <.icon name="hero-plus-mini" /> Queue
      </button>

      <.link
        :if={@alternatives}
        id="release-copies"
        navigate={@alternatives.at}
        class={[
          "inline-flex min-h-target-touch items-center rounded-md px-4",
          "border-[length:var(--sys-border-width-component)] border-border-strong",
          "text-body-md text-on-surface-strong hover:bg-fill-subtle-strong"
        ]}
      >
        {if @alternatives.count == 1,
          do: "1 other version",
          else: "#{@alternatives.count} other versions"}
      </.link>

      <span class="grow"></span>

      <.standing :if={@release.standing} standing={@release.standing} />
    </div>
    """
  end

  # The first track there is something to play of, which is where Play starts.
  defp first_index(release) do
    release.media
    |> Enum.flat_map(& &1.songs)
    |> Enum.reject(&Map.has_key?(release.refused, &1.id))
    |> Enum.find_value(&Map.fetch!(release.queued_at, &1.id))
  end

  # §16.3: not knowing is a third state and is never drawn as sound.
  attr :standing, :map, required: true

  defp standing(%{standing: %{state: :verified}} = assigns) do
    ~H"""
    <span id="release-standing" class="flex items-center gap-3">
      <span class="inline-flex items-center gap-1 rounded-full bg-status-success px-3 py-1 text-body-sm text-on-status-success forced-color-adjust-none">
        <.icon name="hero-shield-check-micro" /> Verified
      </span>
      <span class="text-body-sm text-on-surface-muted">{ago(@standing.at)}</span>
    </span>
    """
  end

  defp standing(%{standing: %{state: :unverified}} = assigns) do
    ~H"""
    <span
      id="release-standing"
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
      id="release-standing"
      navigate={~p"/findings"}
      class="inline-flex min-h-target-touch items-center gap-1 rounded-full bg-status-error px-3 text-body-sm text-on-status-error forced-color-adjust-none"
    >
      <.icon name="hero-exclamation-circle-micro" /> {damaged(@standing.state)}
    </.link>
    """
  end

  defp damaged(:mismatched), do: "Its bytes have changed"
  defp damaged(:unreadable), do: "Its bytes could not be read"

  @doc """
  How long ago something happened, in the words a person says it in.
  """
  @spec ago(DateTime.t(), DateTime.t()) :: String.t()
  def ago(at, now \\ DateTime.utc_now()) do
    days = Date.diff(DateTime.to_date(now), DateTime.to_date(at))

    cond do
      days <= 0 -> "today"
      days == 1 -> "yesterday"
      days < 14 -> "#{days} days ago"
      days < 60 -> "#{div(days, 7)} weeks ago"
      days < 730 -> "#{div(days, 30)} months ago"
      true -> "#{div(days, 365)} years ago"
    end
  end

  # §8.4's band 3: the cover, or §5.3's words in the place it would have gone.
  attr :release, :map, required: true
  attr :name, :string, required: true
  attr :category, :string, required: true

  defp cover(%{release: %{cover: nil}} = assigns) do
    assigns = assign(assigns, :mark, Surfaces.category_icon(assigns.category))

    ~H"""
    <div
      id="release-cover"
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

  defp cover(assigns) do
    ~H"""
    <img
      id="release-cover"
      src={~p"/manifestations/#{@release.cover}/presentation/image-640"}
      alt={"The cover of #{@name}"}
      class={[
        "aspect-square w-48 rounded-md object-cover [grid-area:medium]",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle bg-surface-raised"
      ]}
    />
    """
  end

  # §8.4's band 4: what the bytes are held as, how the release was identified, and how
  # loud it was measured to be — each a recorded fact or its state in words.
  attr :release, :map, required: true

  defp facts(assigns) do
    ~H"""
    <dl
      id="release-facts"
      class={[
        "grid grid-cols-1 gap-px overflow-hidden rounded-md bg-border-subtle [grid-area:facts]",
        if(@release.carriers == [], do: "sm:grid-cols-3", else: "sm:grid-cols-4"),
        "border-[length:var(--sys-border-width-hairline)] border-border-strong"
      ]}
    >
      <%!-- §17.1: a release whose source bytes are not held is data loss, said where what
            it is held as would have gone, and for a release held in part, how much. --%>
      <div class="flex flex-col gap-1 bg-surface-raised px-4 py-2">
        <dt class="text-body-sm text-on-surface-muted">Held as</dt>
        <dd :if={@release.held_as != []} class="text-body-md text-on-surface-strong">
          {Enum.join(@release.held_as, ", ")}
          <span :if={@release.held < @release.tracks} class="block text-body-sm text-on-surface-muted">
            {@release.held} of {@release.tracks} tracks held
          </span>
        </dd>
        <dd :if={@release.held_as == []} class="text-body-md"><.state state="not_held" /></dd>
      </div>
      <div :if={@release.carriers != []} class="flex flex-col gap-1 bg-surface-raised px-4 py-2">
        <dt class="text-body-sm text-on-surface-muted">Ripped from</dt>
        <dd class="text-body-md text-on-surface-strong">
          {Enum.join(@release.carriers, ", ")}{if @release.positions_from == :cue_sheet,
            do: ", with cue sheet"}
        </dd>
      </div>
      <div class="flex flex-col gap-1 bg-surface-raised px-4 py-2">
        <dt class="text-body-sm text-on-surface-muted">Matched by</dt>
        <dd class="text-body-md text-on-surface-strong">
          <.matched identified_by={@release.identified_by} />
        </dd>
      </div>
      <div class="flex flex-col gap-1 bg-surface-raised px-4 py-2">
        <dt class="text-body-sm text-on-surface-muted">Loudness</dt>
        <dd class="text-body-md text-on-surface-strong">
          <.loudness loudness={@release.loudness} />
        </dd>
      </div>
    </dl>
    """
  end

  attr :identified_by, :any, required: true

  # An answer waiting on a person is a value pending a decision rather than an absence, and
  # it is decided where the findings are.
  defp matched(%{identified_by: :candidate} = assigns) do
    ~H"""
    <.link navigate={~p"/findings"} class="underline underline-offset-4">
      A match is waiting for someone to decide it
    </.link>
    """
  end

  defp matched(%{identified_by: {:identified, schemes}} = assigns) do
    assigns = assign(assigns, :said, schemes |> Enum.map(&scheme/1) |> Enum.uniq())

    ~H"""
    <span>{Enum.join(@said, ", ")}</span>
    """
  end

  defp matched(%{identified_by: state} = assigns)
       when state in [:failed, :not_yet_examined, :unknown] do
    assigns = assign(assigns, :state, absence(state))

    ~H"""
    <.state state={@state} />
    """
  end

  defp absence(:failed), do: "attempted_failed"
  defp absence(:not_yet_examined), do: "not_yet_examined"
  defp absence(:unknown), do: "unknown"

  # §5.3: an absence in words in the value's place, under A.8.8's marker for its state.
  attr :state, :string, required: true

  defp state(assigns) do
    ~H"""
    <span class="inline-flex items-center gap-2 text-on-surface-muted">
      <.icon name={"state-" <> String.replace(@state, "_", "-") <> "-micro"} />
      {Absence.words(@state)}
    </span>
    """
  end

  # A clause per scheme MusicBrainz answers and no catch-all, so a scheme the corpus comes
  # to answer reaches a person in words rather than as the registry's key.
  defp scheme("musicbrainz_disc"), do: "Disc ID"
  defp scheme("musicbrainz_release"), do: "Release identifier"
  defp scheme("musicbrainz_release_group"), do: "Release identifier"
  defp scheme("musicbrainz_track"), do: "Track identifiers"
  defp scheme("musicbrainz_recording"), do: "Track identifiers"
  defp scheme("isrc"), do: "ISRC"
  defp scheme("musicbrainz_work"), do: "Work identifiers"

  attr :loudness, :any, required: true

  defp loudness(%{loudness: {:state, state}} = assigns) do
    assigns = assign(assigns, :state, state)

    ~H"""
    <.state state={@state} />
    """
  end

  defp loudness(%{loudness: {:whole, lufs}} = assigns) do
    assigns = assign(assigns, :lufs, lufs)

    ~H"""
    <span>{lufs(@lufs)}</span>
    """
  end

  defp loudness(%{loudness: {:across, low, high, measured, all}} = assigns) do
    assigns = assign(assigns, low: low, high: high, measured: measured, all: all)

    ~H"""
    <span>{figure(@low)} to {lufs(@high)}</span>
    <span :if={@measured < @all} class="block text-body-sm text-on-surface-muted">
      {@measured} of {@all} tracks measured
    </span>
    """
  end

  defp lufs(value), do: "#{figure(value)} LUFS"

  # Loudness is below full scale and so negative, and a minus sign is what it is set in.
  defp figure(value) do
    said = :erlang.float_to_binary(abs(value) * 1.0, decimals: 1)

    if value < 0, do: "−" <> said, else: said
  end

  # §8.4's band 5: the tracks, under the medium they are on and numbered as it numbers
  # them, the one the transport is carrying marked.
  attr :release, :map, required: true
  attr :playing, :any, required: true

  defp tracks(assigns) do
    ~H"""
    <section id="release-tracks" aria-labelledby="release-tracks-heading" class="flex flex-col">
      <div class="mb-2 flex flex-wrap items-baseline gap-3 border-b-[length:var(--sys-border-width-hairline)] border-border-subtle pb-2">
        <h2 id="release-tracks-heading" class="text-title-md font-medium text-on-surface-strong">
          Tracks
        </h2>
        <span class="text-body-sm text-on-surface-muted">{described(@release)}</span>
      </div>

      <div :for={medium <- @release.media} class="flex flex-col">
        <h3
          :if={length(@release.media) > 1}
          class="mt-4 mb-1 px-3 text-caption uppercase tracking-wide text-on-surface-muted"
        >
          Disc {medium.disc}
        </h3>

        <ol class="flex flex-col">
          <li :for={song <- medium.songs}>
            <.track
              song={song}
              title={Map.fetch!(@release.titles, song.id)}
              index={Map.fetch!(@release.queued_at, song.id)}
              refused={@release.refused[song.id]}
              playing={song.id == @playing}
              named_by={song.named_by && @release.named_by[song.named_by]}
            />
          </li>
        </ol>
      </div>
    </section>
    """
  end

  defp described(release) do
    media =
      case length(release.media) do
        1 -> "one medium"
        count -> "#{count} media"
      end

    from =
      case release.positions_from do
        :cue_sheet -> "positions from the cue sheet"
        :tags -> "positions from each file's tags"
      end

    "#{media}, #{from}"
  end

  attr :song, :map, required: true
  attr :title, :string, required: true
  attr :index, :integer, required: true
  attr :refused, :any, required: true
  attr :playing, :boolean, required: true
  attr :named_by, :any, required: true

  # A track there is nothing to play of says why in its row, in words, rather than being a
  # press that does nothing or a row told apart by colour alone (§17.9).
  defp track(%{refused: refusal} = assigns) when not is_nil(refusal) do
    ~H"""
    <div
      id={"release-track-#{@song.id}"}
      class="flex min-h-target-touch items-center gap-3 rounded-sm px-3"
    >
      <span class="w-8 shrink-0 font-mono text-caption text-on-surface-muted">{@song.track}</span>
      <span class="flex min-w-0 grow flex-col">
        <span class="truncate text-body-md text-on-surface-strong">{@title}</span>
        <span class="text-body-sm text-on-surface-muted">{Playback.why(@refused)}</span>
      </span>
    </div>
    """
  end

  defp track(assigns) do
    ~H"""
    <button
      type="button"
      id={"release-track-#{@song.id}"}
      phx-click="play-entry"
      phx-value-index={@index}
      aria-current={@playing && "true"}
      class={[
        "flex min-h-target-touch w-full items-center gap-3 rounded-sm pr-3 text-left",
        "hover:bg-fill-subtle-strong",
        if(@playing,
          do: [
            "pl-3 border-l-[length:var(--sys-border-width-component)] border-border-strong",
            "bg-fill-subtle"
          ],
          else: "pl-[calc(var(--spacing)*3+var(--sys-border-width-component))]"
        )
      ]}
    >
      <span class="w-8 shrink-0 font-mono text-caption text-on-surface-muted">{@song.track}</span>
      <span class="grow truncate text-body-md text-on-surface-strong">
        {@title}
        <span :if={@named_by} class="text-body-sm font-normal text-on-surface-muted">
          — named by {@named_by}
        </span>
      </span>
      <.runs song={@song} />
    </button>
    """
  end

  # How long a track runs, or why that is not known: no reading of the bytes yet, or a
  # reading of a container that states none (§5.3).
  attr :song, :map, required: true

  defp runs(assigns) do
    assigns = assign(assigns, :ms, Release.song_ms(assigns.song))

    ~H"""
    <span :if={@ms} class="shrink-0 font-mono text-caption text-on-surface-muted">
      {Medium.clock(@ms)}
    </span>
    <span :if={is_nil(@ms)} class="shrink-0 text-body-sm">
      <.state state={if @song.probe, do: "unknown", else: "not_yet_examined"} />
    </span>
    """
  end

  # §8.4's band 7: what members wrote first, then what a tool computed of the track the
  # transport is carrying, labelled as computed and by the tool that computed it.
  attr :notes, :list, required: true
  attr :measured, :any, required: true
  attr :measured_title, :any, required: true

  defp notes(assigns) do
    ~H"""
    <section
      id="release-notes"
      aria-label="What has been said about this"
      class="flex flex-col gap-4 sm:flex-row"
    >
      <article
        :for={%{annotation: annotation, by: by} <- @notes}
        class={[
          "flex grow flex-col gap-2 rounded-md bg-surface-overlay px-4 py-3",
          "border-[length:var(--sys-border-width-hairline)] border-border-strong"
        ]}
      >
        <p class="flex items-center gap-2 text-body-sm">
          <span
            aria-hidden="true"
            class="flex size-8 shrink-0 items-center justify-center rounded-full bg-fill-subtle-strong text-on-surface-strong"
          >
            {initial(by)}
          </span>
          <span class="text-on-surface-strong">
            {by || "Someone with no name of their own here"}
          </span>
          <span class="text-on-surface-muted">
            · {Calendar.strftime(annotation.inserted_at, "%-d %B %Y")} · written by a person
          </span>
        </p>
        <p class="text-body-md text-on-surface-strong">{said(annotation.body)}</p>
      </article>

      <article
        :if={@measured}
        id="release-computed"
        class={[
          "flex w-full shrink-0 flex-col gap-2 rounded-md bg-surface-raised px-4 py-3 sm:w-96",
          "border-[length:var(--sys-border-width-hairline)] border-border-strong"
        ]}
      >
        <h2 class="text-body-sm font-medium text-on-surface-muted">Computed, not asserted</h2>
        <p class="text-body-sm text-on-surface-strong">Of {@measured_title}</p>
        <dl class="flex flex-col gap-1 text-body-sm">
          <div :if={@measured.tempo_bpm} class="flex justify-between gap-3">
            <dt class="text-on-surface-muted">Beats per minute</dt>
            <dd class="font-mono text-caption text-on-surface-strong">
              {:erlang.float_to_binary(@measured.tempo_bpm * 1.0, decimals: 1)}
            </dd>
          </div>
          <div :if={@measured.key} class="flex justify-between gap-3">
            <dt class="text-on-surface-muted">Key</dt>
            <dd class="font-mono text-caption text-on-surface-strong">{@measured.key}</dd>
          </div>
          <div :if={@measured.loudness_lufs} class="flex justify-between gap-3">
            <dt class="text-on-surface-muted">Loudness</dt>
            <dd class="font-mono text-caption text-on-surface-strong">
              {lufs(@measured.loudness_lufs)}
            </dd>
          </div>
          <div class="flex justify-between gap-3">
            <dt class="text-on-surface-muted">Produced by</dt>
            <dd class="text-right text-on-surface-muted">{Enum.join(@measured.by, ", ")}</dd>
          </div>
        </dl>
      </article>
    </section>
    """
  end

  defp initial(nil), do: "?"
  defp initial(name), do: name |> String.first() |> String.upcase()

  # A note's body as written. A body that is a map is said field by field, keys included,
  # so nothing in it is dropped; anything other than text, numbers, lists and maps raises.
  defp said(body) when is_binary(body), do: body
  defp said(body) when is_number(body), do: to_string(body)
  defp said(body) when is_list(body), do: Enum.map_join(body, ", ", &said/1)
  defp said(%{"text" => text} = body) when map_size(body) == 1, do: said(text)

  defp said(%{} = body),
    do: Enum.map_join(body, "; ", fn {key, value} -> "#{key}: #{said(value)}" end)

  attr :entries, :list, required: true
  attr :playing, :any, required: true

  defp entries(%{entries: []} = assigns) do
    ~H"""
    <p class="text-body-md text-on-surface-muted">Nothing is held under this.</p>
    """
  end

  defp entries(assigns) do
    ~H"""
    <ol id="music-queue" class="flex flex-col">
      <li :for={{entry, index} <- Enum.with_index(@entries)}>
        <.entry entry={entry} index={index} playing={entry.res_id == @playing} />
      </li>
    </ol>
    """
  end

  attr :entry, :map, required: true
  attr :index, :integer, required: true
  attr :playing, :boolean, required: true

  defp entry(%{entry: %{playable: {:error, _refusal}}} = assigns) do
    ~H"""
    <div class={[
      "flex min-h-target-touch items-center gap-3 px-2",
      "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
    ]}>
      <span class="w-6 shrink-0 font-mono text-caption text-on-surface-muted">{@index + 1}</span>
      <span class="flex min-w-0 grow flex-col">
        <span class="truncate text-body-sm text-on-surface-muted">{@entry.name}</span>
        <span class="truncate text-caption text-on-surface-muted">
          {Playback.why(elem(@entry.playable, 1))}
        </span>
      </span>
    </div>
    """
  end

  defp entry(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="play-entry"
      phx-value-index={@index}
      aria-current={@playing && "true"}
      class={[
        "flex min-h-target-touch w-full items-center gap-3 px-2 text-left",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "hover:bg-fill-subtle-strong",
        @playing && "bg-fill-subtle"
      ]}
    >
      <span class="w-6 shrink-0 font-mono text-caption text-on-surface-muted">{@index + 1}</span>
      <span class="grow truncate text-body-sm text-on-surface-strong">{@entry.name}</span>
      <span class="shrink-0 font-mono text-caption text-on-surface-muted">
        {Medium.clock(extent(@entry.playable))}
      </span>
    </button>
    """
  end

  defp extent({:ok, %{to_ms: to, from_ms: from}}) when is_integer(to), do: to - from

  defp extent({:ok, %{parts: parts}}) do
    durations = Enum.map(parts, & &1.duration_ms)

    if Enum.any?(durations, &is_nil/1), do: nil, else: Enum.sum(durations)
  end
end
