defmodule PluteusWeb.Members do
  @moduledoc """
  §8.4's band 5 for a work that gathers others: a series, a comic series, a podcast.

  The members are listed in the order the serial's own manifestation arranges them, and
  the number on each row is that arrangement rather than a property of the member — a
  source that numbers them differently records its own identifier and renumbers nothing
  (spec-01 §5.4).

  A serial numbered within seasons is listed season by season (§8.3), each under its own
  heading, and each member by its number within its season.

  Three things a row may say that a list of links cannot. A member the household does not
  hold is drawn as not held, with A.8.8's marker, because the gap in a run of episodes is
  the thing a person is looking for and a list that left it out would show a run with no
  gap in it; a run of them is one row saying how many, since a gap twenty-seven rows long
  is one gap. A member resolution answers no name for carries §6.3's composed name, said
  to be one, never a number standing in for one. And
  what this principal has watched is said on the row, for that principal alone (§14.3).
  """

  use PluteusWeb, :html

  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Picture
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  attr :members, :list, required: true

  attr :pictures, :map,
    required: true,
    doc: "each held member's key frame, keyed by its manifestation, from `PluteusWeb.Pictures`"

  attr :word, :string, required: true
  attr :principal_name, :any, default: nil

  def band(%{members: []} = assigns), do: ~H""

  def band(assigns) do
    assigns =
      assigns
      |> assign(:held, Enum.count(assigns.members, & &1.held?))
      |> assign(:watched, Enum.count(assigns.members, & &1.watched?))
      |> assign(:seasons, seasons(assigns.members))

    ~H"""
    <section id="entity-members" aria-labelledby="entity-members-heading" class="mb-10">
      <div class={[
        "mb-4 flex flex-wrap items-baseline gap-4 pb-2",
        "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}>
        <h2 id="entity-members-heading" class="text-title-md font-medium text-on-surface-strong">
          {String.capitalize(@word)}
        </h2>

        <span class="text-body-sm text-on-surface-muted">{said(@held, @word)}</span>

        <span class="grow"></span>

        <span :if={@watched > 0} class="text-caption text-on-surface-muted">
          What you have watched is yours alone
        </span>
      </div>

      <div :for={{season, rows} <- @seasons} class="mb-4 flex flex-col gap-1">
        <h3
          :if={season}
          id={"entity-season-#{season}"}
          class="mb-1 text-title-sm font-medium text-on-surface-strong"
        >
          {seasoned(season)}
        </h3>

        <ol
          class="flex flex-col gap-1"
          aria-labelledby={season && "entity-season-#{season}"}
        >
          <li :for={row <- rows}>
            <.member
              :if={elem(row, 0) == :one}
              member={elem(row, 1)}
              picture={@pictures[elem(row, 1).manifestation_id]}
            />
            <.not_held :if={elem(row, 0) == :run} run={elem(row, 1)} word={@word} />
          </li>
        </ol>
      </div>
    </section>
    """
  end

  # The members in their seasons, in the arrangement's order: a season is the run of
  # members the arrangement puts in it. Where some are in seasons, those in none are under
  # a heading saying so, since beneath the last season they would read as its own; where
  # none is, there is nothing to set them apart from and no heading.
  defp seasons(members) do
    chunks = Enum.chunk_by(members, & &1.season)
    seasoned? = Enum.any?(members, & &1.season)

    Enum.map(chunks, fn [first | _rest] = in_it ->
      {first.season || (seasoned? && "none"), rows(in_it)}
    end)
  end

  defp seasoned("none"), do: "In no season"
  defp seasoned(season), do: "Season #{season}"

  # Each held member a row of its own, and each run of two or more not held one row.
  defp rows(members) do
    members
    |> Enum.chunk_by(& &1.held?)
    |> Enum.flat_map(fn
      [%{held?: false}, _second | _rest] = run -> [{:run, run}]
      one_or_held -> Enum.map(one_or_held, &{:one, &1})
    end)
  end

  attr :run, :list, required: true
  attr :word, :string, required: true

  defp not_held(assigns) do
    assigns = assign(assigns, :count, length(assigns.run))

    ~H"""
    <div
      id={"member-run-#{hd(@run).manifestation_id}"}
      class={[
        "flex min-h-target-touch items-center gap-4 rounded-md px-3 py-2",
        "border-[length:var(--sys-border-width-component)] border-dashed border-border-strong",
        "bg-surface-raised"
      ]}
    >
      <.ordinal number={span(@run)} />
      <.icon name="state-not-held-mini" class="shrink-0 text-on-surface-muted" />
      <span class="grow text-body-md text-on-surface-muted">
        {Words.capitalized(Words.number(@count))} {@word} are not held.
      </span>
    </div>
    """
  end

  # The numbers a run spans, where the arrangement numbers both its ends.
  defp span(run) do
    case {hd(run).number, List.last(run).number} do
      {first, last} when is_integer(first) and is_integer(last) -> "#{first}–#{last}"
      _unnumbered -> nil
    end
  end

  attr :member, :map, required: true
  attr :picture, :map, default: nil, doc: "its key frame, where it is a moving image"

  defp member(%{member: %{held?: false}} = assigns) do
    ~H"""
    <div
      id={"member-#{@member.manifestation_id}"}
      class={[
        "flex min-h-target-touch items-center gap-4 rounded-md px-3 py-2",
        "border-[length:var(--sys-border-width-component)] border-dashed border-border-strong",
        "bg-surface-raised"
      ]}
    >
      <.ordinal number={@member.number} />
      <span class="flex min-w-0 grow flex-col">
        <span dir="auto" class="truncate text-body-md text-on-surface-muted">
          {@member.name}
        </span>
        <span :if={!@member.named?} class="truncate text-body-sm text-on-surface-muted">
          {composed()}
        </span>
      </span>
      <span class="inline-flex shrink-0 items-center gap-1 text-body-sm text-on-surface-muted">
        <.icon name="state-not-held-micro" class="shrink-0" /> Not held
      </span>
    </div>
    """
  end

  defp member(assigns) do
    assigns =
      assign(
        assigns,
        :mark,
        assigns.member.category && Surfaces.category_icon(assigns.member.category)
      )

    ~H"""
    <.link
      id={"member-#{@member.manifestation_id}"}
      navigate={path(@member)}
      class={[
        "flex min-h-target-touch items-center gap-4 rounded-md px-3 py-2",
        "hover:bg-fill-subtle-strong",
        @member.resumed_ms && "bg-fill-subtle"
      ]}
    >
      <.ordinal number={@member.number} />

      <span
        :if={@picture}
        class="flex h-14 w-24 shrink-0 items-center justify-center overflow-hidden rounded-sm bg-surface-raised"
      >
        <Picture.picture id={"member-picture-#{@member.manifestation_id}"} picture={@picture}>
          <.icon :if={@mark} name={@mark.glyph} class={Picture.hue(@mark.class)} />
          <.icon :if={!@mark} name="state-not-yet-examined" class="text-on-surface-muted" />
        </Picture.picture>
      </span>

      <span class="flex min-w-0 grow flex-col">
        <%!-- Wrapped, not truncated: an episode's name is how a person finds it, and the
              part that tells two apart is as often the end of it as the start. --%>
        <span dir="auto" class="break-words text-body-md text-on-surface-strong">
          {@member.name}
        </span>
        <span class="truncate text-body-sm text-on-surface-muted">{beneath(@member)}</span>
        <%!-- §5.3 renders a name nothing can show by §6.3's composed one, so what the row
              says is what that name is. No §5.2 state is said: a res arrives here either
              named only by its identifier or by names this profile excludes, and nothing
              records which. --%>
        <span :if={!@member.named?} class="truncate text-body-sm text-on-surface-muted">
          {composed()}
        </span>
      </span>

      <span :if={@member.resumed_ms} class="shrink-0 text-body-sm text-on-surface-strong">
        Resume
      </span>

      <span
        :if={!@member.resumed_ms and @member.watched?}
        class="shrink-0 text-body-sm text-on-surface-muted"
      >
        Watched
      </span>
    </.link>
    """
  end

  @doc """
  Where a row goes: the surface §12.1 presents that kind of holding on, and the holding's
  own page where its category is presented by a page rather than by a surface.

  A clause per segment and no catch-all, as `PluteusWeb.EntityLive` has, because a route
  is verified against the router only where it is written out.
  """
  @spec path(map()) :: String.t()
  def path(%{work_id: id, category: category}) when is_binary(id) and is_binary(category) do
    case Surfaces.surface_of(category) do
      nil -> ~p"/works/#{id}"
      segment -> surface_path(id, segment)
    end
  end

  def path(%{work_id: id}) when is_binary(id), do: ~p"/works/#{id}"
  def path(%{manifestation_id: id}), do: ~p"/manifestations/#{id}"

  defp surface_path(id, "play"), do: ~p"/works/#{id}/play"
  defp surface_path(id, "read"), do: ~p"/works/#{id}/read"
  defp surface_path(id, "view"), do: ~p"/works/#{id}/view"

  attr :number, :any, required: true

  # A member the serial does not number carries no number: §5.4 makes the figure an
  # arrangement, and one invented here would be this deployment numbering what it holds.
  defp ordinal(assigns) do
    ~H"""
    <span class="w-12 shrink-0 text-end font-mono text-caption text-on-surface-muted">
      {@number}
    </span>
    """
  end

  # What is known about the member beside its name: when it was issued, how long it is,
  # and how far into it this principal is. Each is left out where nothing recorded it
  # rather than drawn as a dash.
  defp beneath(member) do
    [member.issued, reached(member)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  @doc """
  What a name composed under §6.3 is said to be, wherever one stands in a name's place.
  """
  @spec composed() :: String.t()
  def composed, do: "A name composed from what it is related to"

  defp reached(%{resumed_ms: nil, extent_ms: nil}), do: nil
  defp reached(%{resumed_ms: nil, extent_ms: extent}), do: Medium.clock(extent)

  defp reached(%{resumed_ms: at, extent_ms: nil}), do: "#{Medium.clock(at)} in"

  defp reached(%{resumed_ms: at, extent_ms: extent}),
    do: "#{Medium.clock(at)} of #{Medium.clock(extent)}"

  defp said(0, _word), do: "none held, in arrangement order"
  defp said(1, word), do: "1 #{singular(word)} held, in arrangement order"
  defp said(held, word), do: "#{held} #{word} held, in arrangement order"

  defp singular(word), do: String.trim_trailing(word, "s")
end
