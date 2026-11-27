defmodule PluteusWeb.Surfaces.Song do
  @moduledoc """
  A song's page, as the "A song and its recordings" board draws it ([spec-10] §8.4, §8.1).

  The song is shown through the recording that plays for the person looking. Its bands, in
  order: what it is and who performs it; Play, Queue and the door to the other versions,
  which states how many there are (§8.1); the question §8.1 asks once where two recordings
  cannot be told apart; and, side by side once the door is open, which recording plays
  and what is known of the one that does.

  Every fact says where it came from (§15.3), and the two a person may say — what kind of
  recording it is, and which recordings are the same song — are said and changed where
  they are shown (§15.1, §15.4).
  """

  use PluteusWeb, :html

  import PluteusWeb.Choice, only: [choice: 1]

  alias Pluteus.Catalog.WorkTypes
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Absence
  alias PluteusWeb.Deciding
  alias PluteusWeb.Finder
  alias PluteusWeb.Members
  alias PluteusWeb.Native
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  attr :page, :map, required: true
  attr :versions_open, :boolean, required: true
  attr :kinds_open, :boolean, required: true
  attr :tie_dismissed, :boolean, required: true
  attr :deciding, :map, required: true
  attr :cards, :map, required: true
  attr :decided, :map, default: nil
  attr :principal_name, :string, default: nil
  attr :same_track, :map, default: nil

  def page(assigns) do
    assigns =
      assigns
      |> assign(:icon, Surfaces.category_icon(assigns.page.category))
      |> assign(:words, Surfaces.sameness(assigns.page.category))

    ~H"""
    <div id="song" class="flex w-full flex-col gap-4 px-4 py-8 sm:px-6 lg:px-10">
      <header class="flex flex-col gap-2">
        <p class="flex items-center gap-2 text-body-sm text-on-surface-muted">
          <.icon name={@icon.glyph <> "-mini"} class="text-class-audio" />
          <span id="song-kind">
            {Words.capitalized(@words.nouns.work)} · {counted(@page.versions, @icon)}
          </span>
        </p>
        <h1 id="song-name" dir="auto" class="text-title-lg font-medium text-on-surface-strong">
          {@page.name}
        </h1>
        <p id="song-byline" class="text-body-md text-on-surface-muted">
          <.byline playing={@page.playing} artists={@page.artists} />
        </p>
      </header>

      <div class="flex flex-col gap-2 sm:flex-row sm:flex-wrap sm:items-center sm:gap-3">
        <button
          type="button"
          id="song-play"
          phx-click="song-play"
          class={[
            "inline-flex min-h-target-touch items-center justify-center gap-2 rounded-md px-6",
            "bg-class-audio text-body-md text-on-class forced-color-adjust-none"
          ]}
        >
          <.icon name="hero-play-mini" /> Play
        </button>

        <div class="flex gap-2 sm:contents">
          <.button
            type="button"
            id="song-queue"
            phx-click="song-queue"
            variant="subtle"
            class="grow sm:grow-0"
          >
            <.icon name="hero-plus-mini" /> Queue
          </.button>

          <.button
            :if={@page.selection.alternatives > 0}
            type="button"
            id="song-versions-door"
            phx-click="song-versions"
            aria-expanded={to_string(@versions_open)}
            aria-controls="song-versions"
            variant="subtle"
            class="grow sm:grow-0"
          >
            {versions_door(@page.selection.alternatives)}
          </.button>
        </div>

        <.button
          :if={@page.playing && @page.playing.places != []}
          type="button"
          id="song-same"
          phx-click="same-track"
          aria-expanded={to_string(@same_track != nil)}
          aria-controls="same-track"
          variant="subtle"
        >
          <.icon name="hero-square-2-stack-mini" /> Same as another…
        </.button>
      </div>

      <.same_track :if={@same_track} same_track={@same_track} name={@page.name} />

      <.tie
        :if={@page.selection.by == :tied and not @tie_dismissed}
        page={@page}
        icon={@icon}
      />

      <div
        :if={@decided}
        id="song-decided"
        class={[
          "flex items-center gap-3 rounded-md px-4 py-3",
          "bg-surface-subtle border-[length:var(--sys-border-width-hairline)] border-border-subtle"
        ]}
      >
        <.icon name="hero-check-circle-mini" class="shrink-0 text-on-surface-muted" />
        <p class="text-body-md text-on-surface-strong">{@decided.said}</p>
      </div>

      <div class={[
        "grid items-start gap-8",
        @versions_open && "lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)]"
      ]}>
        <.versions :if={@versions_open} page={@page} />

        <div class="flex min-w-0 flex-col">
          <.kind page={@page} kinds_open={@kinds_open} />
          <.also
            :if={@page.also != []}
            page={@page}
            deciding={@deciding}
            cards={@cards}
            principal_name={@principal_name}
          />
          <.performer page={@page} />
          <.held_as :if={@page.held_as} held_as={@page.held_as} />

          <p class={[
            "mt-2 flex items-center gap-3 rounded-md bg-fill-subtle p-4 text-body-sm text-on-surface-muted",
            "border-[length:var(--sys-border-width-component)] border-border-component"
          ]}>
            <.icon name="hero-information-circle-mini" class="shrink-0" />
            What a recording is, and what it is the same as, is visible to everyone in the household.
          </p>
        </div>
      </div>
    </div>
    """
  end

  # The finder: each offer raises the pair with a track of the recording that plays and
  # opens its card on the findings surface, where the level they are the same at is
  # decided. Nothing is joined from here. A recording held as several tracks asks which of
  # them first, and offers nothing it could raise until it is answered.
  attr :same_track, :map, required: true
  attr :name, :string, required: true

  defp same_track(assigns) do
    ~H"""
    <Finder.finder
      id="same-track"
      state={@same_track}
      change="same-track-find"
      choose="same-track-raise"
      cancel={JS.push("same-track") |> JS.focus(to: "#song-same")}
      looking="Looking for the tracks known by that…"
      offered="Tracks known by that"
      explained="Choosing one raises the pair on Findings, where you decide what the two are. Nothing is joined from here."
      unready={
        if @same_track.this, do: nil, else: "Choose which of this recording's tracks it is first."
      }
    >
      <form
        :if={length(@same_track.own) > 1}
        id="same-track-own-form"
        phx-change="same-track-this"
      >
        <fieldset
          id="same-track-own"
          aria-labelledby="same-track-own-heading"
          class="flex min-w-0 flex-col gap-1"
        >
          <h3
            id="same-track-own-heading"
            class="mb-1 text-body-md font-medium text-on-surface-strong"
          >
            This recording is held more than once. Which of them is it?
          </h3>
          <.choice
            :for={own <- @same_track.own}
            id={"same-track-own-#{own.id}"}
            name="this"
            value={own.id}
            checked={@same_track.this == own.id}
            label={own.said}
          />
        </fieldset>
      </form>

      <:question>Which is the same as <bdi>{@name}</bdi>?</:question>
    </Finder.finder>
    """
  end

  attr :playing, :map, required: true
  attr :artists, :list, required: true

  defp byline(assigns) do
    assigns = assign(assigns, :place, assigns.playing.places |> List.first())

    ~H"""
    <span :for={{artist, index} <- Enum.with_index(@artists)}>
      <span :if={index > 0}>, </span>
      <.link
        id={"song-artist-#{artist.id}"}
        navigate={"/#{Native.paths()[artist.kind]}/#{artist.id}"}
        dir="auto"
        class="inline-flex text-on-surface-strong underline decoration-border-strong underline-offset-4"
      >
        {artist.name}
      </.link>
    </span>
    <span :if={@artists != [] and @place}> · </span>
    <span :if={@place && @place.album}>
      on <.link
        id="song-release"
        navigate={Members.path(%{work_id: @place.album.work_id, category: "album"})}
        dir="auto"
        class="inline-flex text-on-surface-strong underline decoration-border-strong underline-offset-4"
      >
        {@place.album.name}
      </.link>{if @place.year, do: ", #{@place.year}"}
    </span>
    <span :if={@place && is_nil(@place.album)}>a file on its own</span>
    <span :if={@playing.length_ms}>{" · " <> Medium.clock(@playing.length_ms)}</span>
    """
  end

  attr :page, :map, required: true
  attr :icon, :map, required: true

  # §8.1: asked once, beside the action, only while nothing tells two recordings apart.
  defp tie(assigns) do
    ~H"""
    <section
      id="song-tie"
      aria-labelledby="song-tie-question"
      class={[
        "flex flex-col gap-3 rounded-md bg-fill-subtle p-4 lg:flex-row lg:items-center lg:gap-4",
        "border-[length:var(--sys-border-width-component)] border-border-strong"
      ]}
    >
      <p
        id="song-tie-question"
        class="flex grow items-start gap-3 text-body-md text-on-surface-strong"
      >
        <.icon name="hero-question-mark-circle-mini" class="mt-0.5 shrink-0" />
        <span>
          {Words.capitalized(Words.number(length(@page.selection.tied)))} of these {@icon.counted} can't be told apart, and nobody has chosen, so {where(
            @page.playing
          )} plays. Play that one from now on?
        </span>
      </p>
      <div class="flex flex-wrap gap-2">
        <.button
          type="button"
          id="song-tie-yes"
          phx-click="song-tie-yes"
          variant="strong"
          class="grow"
        >
          Yes
        </.button>
        <.button
          type="button"
          id="song-tie-another"
          phx-click="song-tie-another"
          variant="subtle"
          class="grow"
        >
          Another one
        </.button>
        <.button
          type="button"
          id="song-tie-unknown"
          phx-click="song-tie-unknown"
          variant="subtle"
          class="grow"
        >
          I don't know
        </.button>
      </div>
    </section>
    """
  end

  attr :page, :map, required: true

  # §8.1's alternatives, each told apart by what distinguishes it (§8.2), the one that plays
  # chosen. Choosing records this person's answer and nobody else's (§14.5).
  defp versions(assigns) do
    ~H"""
    <section id="song-versions" aria-labelledby="song-which" class="flex min-w-0 flex-col gap-2">
      <div class="flex flex-col gap-0.5">
        <h2 id="song-which" class="text-title-md font-medium text-on-surface-strong">
          Which plays for you
        </h2>
        <p class="text-body-sm text-on-surface-muted">Your choice. Nobody else's changes.</p>
      </div>

      <form id="song-choosing" phx-change="song-choose">
        <fieldset aria-labelledby="song-which" class="flex min-w-0 flex-col gap-1">
          <.choice
            :for={version <- @page.versions}
            id={"song-version-#{version.expression_id}"}
            name="expression"
            value={version.expression_id}
            checked={version.expression_id == @page.selection.expression.id}
            disabled={version.places == []}
            label={version_label(version)}
            said={version_said(version, @page.selection)}
          />
        </fieldset>
      </form>
    </section>
    """
  end

  attr :page, :map, required: true
  attr :kinds_open, :boolean, required: true

  # spec-01 §6.5's performance: a person's to say, said by whoever said it, and changed here.
  defp kind(assigns) do
    assigns = assign(assigns, :playing, assigns.page.playing)

    ~H"""
    <.row label="Kind of recording" id="song-kind-row">
      <span :if={@playing.kind} id="song-kind-value" class="text-body-md text-on-surface-strong">
        {Surfaces.recording_kind(@playing.kind).name}
      </span>
      <span
        :if={!@playing.kind}
        id="song-kind-value"
        class="inline-flex items-center gap-2 text-body-md text-on-surface-strong"
      >
        <.icon name="state-not-yet-examined-micro" class="shrink-0 text-on-surface-muted" />
        {Words.capitalized(Absence.words("not_yet_examined"))}
      </span>
      <span :if={@playing.said} class="text-caption text-on-surface-muted">
        Said by <bdi>{@playing.said.by}</bdi> on {day(@playing.said.at)}
      </span>

      <.button
        type="button"
        id="song-say-kind"
        phx-click="song-say-kind"
        aria-expanded={to_string(@kinds_open)}
        aria-controls="song-kinds"
        variant="strong"
        class="mt-1 self-stretch sm:self-start"
      >
        Say what kind
      </.button>

      <form :if={@kinds_open} id="song-kinds-form" phx-change="song-kind" class="mt-2">
        <fieldset id="song-kinds" aria-label="Kind of recording" class="flex min-w-0 flex-col gap-0.5">
          <.choice
            :for={value <- kinds()}
            id={"song-kind-#{value}"}
            name="kind"
            value={value}
            checked={@playing.kind == value}
            label={Surfaces.recording_kind(value).name}
            said={Surfaces.recording_kind(value).described}
          />
          <.choice
            id="song-kind-unsaid"
            name="kind"
            value="unsaid"
            checked={is_nil(@playing.kind)}
            label={Surfaces.unsaid_kind()}
          />
        </fieldset>
      </form>
    </.row>
    """
  end

  attr :page, :map, required: true
  attr :deciding, :map, required: true
  attr :cards, :map, required: true
  attr :principal_name, :string, default: nil

  # §15.4: a decision that two recordings are one song is changed from where it is shown.
  defp also(assigns) do
    assigns = assign(assigns, :work, Surfaces.sameness(assigns.page.category).nouns.work)

    ~H"""
    <.row label="Also this song" id="song-also">
      <div :for={row <- @page.also} id={"song-also-#{row.candidate.id}"} class="flex flex-col gap-1">
        <.link
          id={"song-also-link-#{row.expression_id}"}
          navigate={"/expressions/#{row.expression_id}"}
          dir="auto"
          class="inline-flex min-h-target-touch items-center self-start text-body-md text-on-surface-strong underline decoration-border-strong underline-offset-4"
        >
          {row.name}
        </.link>
        <span class="text-caption text-on-surface-muted">
          Another performance of this {@work}, said by <bdi>{row.said_by}</bdi> on {day(row.said_at)}
        </span>
        <.button
          type="button"
          id={"decide-how-#{row.candidate.id}"}
          phx-click="decide-how"
          phx-value-id={row.candidate.id}
          aria-expanded={to_string(Map.has_key?(@deciding, row.candidate.id))}
          aria-controls={"deciding-#{row.candidate.id}"}
          aria-label={
            "Not right? Change what #{Words.isolated(row.said_by)} said about #{Words.isolated(row.name)}"
          }
          variant="subtle"
          class="mt-1 self-stretch sm:self-start"
        >
          Not right?
        </.button>

        <Deciding.panel
          :if={@deciding[row.candidate.id]}
          card={Map.fetch!(@cards, row.candidate.id)}
          deciding={@deciding[row.candidate.id]}
          principal_name={@principal_name}
        />
      </div>
    </.row>
    """
  end

  attr :page, :map, required: true

  defp performer(assigns) do
    ~H"""
    <.row :if={@page.artists != []} label="Performer" id="song-performer">
      <.link
        :for={artist <- @page.artists}
        id={"song-performer-#{artist.id}"}
        navigate={"/#{Native.paths()[artist.kind]}/#{artist.id}"}
        dir="auto"
        class="inline-flex min-h-target-touch items-center self-start text-body-md text-on-surface-strong underline decoration-border-strong underline-offset-4"
      >
        {artist.name}
      </.link>
      <span class="text-caption text-on-surface-muted">{performed_as(@page.performed_as)}</span>
    </.row>
    """
  end

  attr :held_as, :map, required: true

  defp held_as(assigns) do
    ~H"""
    <.row label="Held as" id="song-held-as">
      <span class="text-body-md text-on-surface-strong">
        {Enum.join(
          Enum.reject(
            [@held_as.format, @held_as.length_ms && Medium.clock(@held_as.length_ms)],
            &is_nil/1
          ),
          " · "
        )}
      </span>
      <span class="text-caption text-on-surface-muted">Measured from the file itself</span>
    </.row>
    """
  end

  attr :label, :string, required: true
  attr :id, :string, required: true
  slot :inner_block, required: true

  # A fact: its label beside its value at width, above it on a phone.
  defp row(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "flex flex-col gap-1 py-3 sm:flex-row sm:items-start sm:gap-3",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <span class="text-body-sm text-on-surface-muted sm:w-32 sm:shrink-0">{@label}</span>
      <div class="flex min-w-0 grow flex-col gap-1">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  defp counted([_one], icon), do: "1 #{String.downcase(icon.one)}"
  defp counted(versions, icon), do: "#{length(versions)} #{icon.counted}"

  defp versions_door(1), do: "1 other version"
  defp versions_door(count), do: "#{count} other versions"

  defp kinds, do: WorkTypes.vocabulary("performance")

  # A recording told apart by where it is held, and by its kind where it is on no release.
  defp version_label(%{places: []}), do: "No file is held for this one"

  defp version_label(version) do
    on = for %{album: album} = place <- version.places, album, do: on_release(place)

    where =
      case on do
        [] -> [version.kind && Surfaces.recording_kind(version.kind).name, "a file on its own"]
        releases -> ["On " <> Words.listed(releases)]
      end

    (where ++ [version.length_ms && Medium.clock(version.length_ms)])
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
    |> Words.capitalized()
  end

  defp on_release(%{album: album, year: nil}), do: Words.isolated(album.name)
  defp on_release(%{album: album, year: year}), do: "#{Words.isolated(album.name)}, #{year}"

  defp version_said(version, selection) do
    kind =
      case version do
        %{kind: nil} ->
          "Kind not said"

        %{kind: kind, said: nil} ->
          Words.capitalized(Surfaces.recording_kind(kind).one)

        %{kind: kind, said: said} ->
          "#{Words.capitalized(Surfaces.recording_kind(kind).one)}, said by " <>
            Words.isolated(said.by)
      end

    if version.expression_id == selection.expression.id,
      do: "#{kind} · #{plays(selection.by)}",
      else: kind
  end

  # Why the recording that plays is the one that does (§8.6: where it is not what the
  # person asked for, it is said).
  defp plays(:chosen), do: "plays for you, as you chose"
  defp plays(:nearest), do: "plays now, being nearest what the song is"
  defp plays(:preferred), do: "plays now, in the language you prefer"
  defp plays(:tied), do: "plays now, though nobody chose it"
  defp plays(:only), do: "the only one"

  defp where(%{places: [%{album: nil} | _rest]}), do: "the file on its own"

  defp where(%{places: [%{album: album} | _rest]}),
    do: "the one on #{Words.isolated(album.name)}"

  defp performed_as(:automatic), do: "From the file's tags"
  defp performed_as(:local), do: "As the household corrected it"
  defp performed_as(:seeded), do: "From what the deployment was seeded with"
  defp performed_as(nil), do: "Nobody is credited"

  defp day(at), do: Calendar.strftime(at, "%-d %B %Y")
end
