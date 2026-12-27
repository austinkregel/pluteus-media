defmodule PluteusWeb.Members do
  @moduledoc "The members of a work that gathers others, season by season."

  use PluteusWeb, :html

  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Picture
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  attr :members, :list, required: true

  attr :pictures, :map, required: true, doc: "each held member's key frame, by manifestation"

  attr :word, :string, required: true
  attr :one, :string, required: true, doc: "the word for one member"
  attr :season, :any, required: true, doc: "the season shown, as `seasons/1` keys it"

  def band(%{members: []} = assigns), do: ~H""

  def band(assigns) do
    seasons = seasons(assigns.members)
    {shown, in_it} = List.keyfind!(seasons, assigns.season, 0)

    assigns =
      assigns
      |> assign(:seasons, seasons)
      |> assign(:shown, shown)
      |> assign(:in_it, in_it)

    ~H"""
    <section id="entity-members" aria-labelledby="entity-members-heading" class="flex flex-col gap-3">
      <h2 id="entity-members-heading" class="sr-only">{String.capitalize(@word)}</h2>

      <div
        :if={length(@seasons) > 1}
        id="entity-seasons"
        role="group"
        aria-label="Seasons"
        class="flex flex-wrap gap-1 self-start"
      >
        <button
          :for={{key, in_it} <- @seasons}
          type="button"
          id={"entity-season-#{key}-choice"}
          phx-click="season"
          phx-value-season={key}
          aria-pressed={to_string(key == @shown)}
          class={[
            "group inline-flex min-h-control-height items-center gap-2 rounded-sm px-3 text-body-sm",
            "border-[length:var(--sys-border-width-component)] border-transparent text-on-surface-muted",
            "hover:text-on-surface-strong",
            "aria-pressed:border-border-strong aria-pressed:bg-surface-raised",
            "aria-pressed:text-on-surface-strong"
          ]}
        >
          <.icon name="hero-check-circle-micro" class="hidden shrink-0 group-aria-pressed:block" />
          {seasoned(key)}
          <span class="tabular-nums text-on-surface-muted">
            <span class="sr-only">, </span>{length(in_it)}<span class="sr-only"> {noun_for(length(in_it), @one, @word)}</span>
          </span>
        </button>
      </div>

      <div class={[
        "rounded-md bg-surface-raised",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}>
        <div class={[
          "flex flex-wrap items-baseline gap-x-3 gap-y-1 px-4 py-3",
          "border-b-[length:var(--sys-border-width-hairline)] border-border-subtle"
        ]}>
          <h3
            :if={@shown}
            id={"entity-season-#{@shown}"}
            class="text-body-md font-semibold text-on-surface-strong"
          >
            {seasoned(@shown)}
          </h3>
          <span id="entity-members-said" class="text-caption text-on-surface-muted">
            {said(@in_it, @one, @word)}
          </span>
        </div>

        <ol
          aria-labelledby={if @shown, do: "entity-season-#{@shown}", else: "entity-members-heading"}
          class="divide-y divide-border-subtle"
        >
          <li :for={row <- rows(@in_it)}>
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

  attr :extras, :list, required: true
  attr :pictures, :map, required: true, doc: "each extra's key frame, by manifestation"

  def extras(%{extras: []} = assigns), do: ~H""

  def extras(assigns) do
    ~H"""
    <details
      id="entity-extras"
      class={[
        "rounded-md bg-surface-raised",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <summary class="flex min-h-control-height cursor-pointer flex-wrap items-baseline gap-x-3 gap-y-1 px-4 py-3">
        <h2 id="entity-extras-heading" class="text-body-md font-semibold text-on-surface-strong">
          Extras
        </h2>
        <span id="entity-extras-said" class="text-caption text-on-surface-muted">
          {[length(@extras), lasted(lasting(@extras))] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")}
        </span>
      </summary>

      <ul aria-labelledby="entity-extras-heading" class="divide-y divide-border-subtle">
        <li :for={extra <- @extras}>
          <.member member={extra} picture={@pictures[extra.manifestation_id]} />
        </li>
      </ul>
    </details>
    """
  end

  @doc "The members grouped by season, each keyed by its season, by none, or nil where nothing is seasoned."
  @spec seasons([map()]) :: [{String.t() | nil, [map()]}]
  def seasons(members) do
    seasoned? = Enum.any?(members, & &1.season)
    keyed = &key(&1.season, seasoned?)
    grouped = Enum.group_by(members, keyed)

    members
    |> Enum.map(keyed)
    |> Enum.uniq()
    |> Enum.map(&{&1, Map.fetch!(grouped, &1)})
  end

  @doc "The season key a member is listed under."
  @spec season_of(map(), [map()]) :: String.t() | nil
  def season_of(member, members), do: key(member.season, Enum.any?(members, & &1.season))

  defp key(_season, false), do: nil
  defp key(nil, true), do: "none"
  defp key(season, true), do: to_string(season)

  @doc "Where a member sits in its serial, in words."
  @spec placed(map(), String.t()) :: String.t()
  def placed(%{season: season, number: number}, one)
      when is_integer(season) and is_integer(number),
      do: "season #{season}, #{one} #{number}"

  def placed(%{number: number}, one) when is_integer(number), do: "#{one} #{number}"
  def placed(%{name: name}, _one), do: Words.isolated(name)

  @doc "How much of a member has been reached, as a fraction, or nil."
  @spec reached_fraction(map()) :: float() | nil
  def reached_fraction(%{resumed_ms: at, extent_ms: extent})
      when is_integer(at) and is_integer(extent) and extent > 0,
      do: at / extent

  def reached_fraction(%{resumed_ms: nil, watched?: true}), do: 1.0
  def reached_fraction(_member), do: nil

  @doc "The summed length of the held members, how many it sums, and how many members there are."
  @spec lasting([map()]) :: {non_neg_integer(), non_neg_integer(), non_neg_integer()}
  def lasting(members) do
    measured = Enum.filter(members, &(&1.held? and &1.extent_ms))

    {measured |> Enum.map(& &1.extent_ms) |> Enum.sum(), length(measured), length(members)}
  end

  @doc "A summed length in words, with how many it covers where it does not cover them all."
  @spec lasted({non_neg_integer(), non_neg_integer(), non_neg_integer()}) :: String.t() | nil
  def lasted({_total, 0, _all}), do: nil
  def lasted({total, all, all}), do: Medium.running(total)
  def lasted({total, measured, all}), do: "#{Medium.running(total)} in #{measured} of #{all}"

  @doc "The word for a member once it has been played through, by its category."
  @spec finished(String.t() | nil) :: String.t()
  def finished(nil), do: "Played"

  def finished(category) do
    cond do
      Surfaces.watched?(category) -> "Watched"
      Surfaces.surface_of(category) == "read" -> "Read"
      true -> "Played"
    end
  end

  @doc "The verb a category's primary action is said by."
  @spec verb(String.t() | nil) :: String.t()
  def verb(nil), do: "Open"

  def verb(category) do
    case Surfaces.surface_of(category) do
      "play" -> "Play"
      "read" -> "Read"
      "view" -> "View"
      nil -> "Open"
    end
  end

  defp said(members, one, word) do
    [counted_word(length(members), one, word), lasted(lasting(members))]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp counted_word(count, one, word), do: "#{count} #{noun_for(count, one, word)}"

  defp noun_for(1, one, _word), do: one
  defp noun_for(_count, _one, word), do: word

  defp seasoned("none"), do: "No season"
  defp seasoned(season), do: "Season #{season}"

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
      class="flex min-h-control-height items-center gap-4 px-3 py-2"
    >
      <.ordinal number={span(@run)} />
      <.icon name="state-not-held-mini" class="shrink-0 text-on-surface-muted" />
      <span class="grow text-body-sm text-on-surface-muted">
        {@count} {@word} not held
      </span>
    </div>
    """
  end

  defp span(run) do
    case {hd(run).number, List.last(run).number} do
      {first, last} when is_integer(first) and is_integer(last) -> "#{first}–#{last}"
      _unnumbered -> nil
    end
  end

  attr :member, :map, required: true
  attr :picture, :map, default: nil, doc: "the key frame, where it is a moving image"

  defp member(%{member: %{held?: false}} = assigns) do
    ~H"""
    <div
      id={"member-#{@member.manifestation_id}"}
      class="flex min-h-control-height items-center gap-4 px-3 py-2"
    >
      <.ordinal number={@member.number} />
      <span dir="auto" class="min-w-0 grow truncate text-body-md text-on-surface-muted">
        {@member.name}
      </span>
      <span class="inline-flex shrink-0 items-center gap-1 text-body-sm text-on-surface-muted">
        <.icon name="state-not-held-micro" class="shrink-0" /> Not held
      </span>
    </div>
    """
  end

  defp member(assigns) do
    assigns =
      assigns
      |> assign(:mark, assigns.member.category && Surfaces.category_icon(assigns.member.category))
      |> assign(:fraction, reached_fraction(assigns.member))

    ~H"""
    <.link
      id={"member-#{@member.manifestation_id}"}
      navigate={path(@member)}
      class="flex min-h-control-height items-center gap-4 px-3 py-2 hover:bg-fill-subtle"
    >
      <.ordinal number={@member.number} />

      <span
        :if={@picture}
        class={[
          "relative flex aspect-video w-24 shrink-0 items-center justify-center overflow-hidden",
          "rounded-sm bg-surface-overlay sm:w-32"
        ]}
      >
        <Picture.picture id={"member-picture-#{@member.manifestation_id}"} picture={@picture}>
          <.icon :if={@mark} name={@mark.glyph} class={Picture.hue(@mark.class)} />
          <.icon :if={!@mark} name="state-not-yet-examined" class="text-on-surface-muted" />
        </Picture.picture>
        <span
          :if={@fraction}
          id={"member-reached-#{@member.manifestation_id}"}
          aria-hidden="true"
          class="absolute bottom-0 start-0 h-1 bg-on-surface-strong"
          style={"width: #{Float.round(@fraction * 100, 1)}%"}
        >
        </span>
      </span>

      <span class="flex min-w-0 grow flex-col gap-0.5">
        <span dir="auto" class="line-clamp-2 break-words text-body-md text-on-surface-strong">
          {@member.name}
        </span>
        <span class="inline-flex min-w-0 items-center gap-1 text-caption tabular-nums text-on-surface-muted">
          <.icon
            :if={@member.watched? and !@member.resumed_ms}
            name="hero-check-circle-micro"
            class="shrink-0"
          />
          <span class="truncate">{beneath(@member)}</span>
        </span>
      </span>
    </.link>
    """
  end

  @doc "The link target for a row."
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

  defp ordinal(assigns) do
    ~H"""
    <span class="w-10 shrink-0 text-end font-mono text-caption text-on-surface-muted">
      {@number}
    </span>
    """
  end

  defp beneath(member) do
    [member.issued, watched(member), reached(member)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp watched(%{watched?: true, resumed_ms: nil, category: category}), do: finished(category)
  defp watched(_member), do: nil

  @doc "How far a member has been reached, or its length."
  @spec reached(map()) :: String.t() | nil
  def reached(%{resumed_ms: nil, extent_ms: nil}), do: nil
  def reached(%{resumed_ms: nil, extent_ms: extent}), do: Medium.clock(extent)

  def reached(%{resumed_ms: at, extent_ms: nil}), do: "#{Medium.clock(at)} in"

  def reached(%{resumed_ms: at, extent_ms: extent}),
    do: "#{Medium.clock(at)} of #{Medium.clock(extent)}"
end
