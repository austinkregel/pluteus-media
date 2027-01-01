defmodule PluteusWeb.OneByOne do
  @moduledoc "Things decided one after another: where one stands, what was decided last, and opening what it is about."

  use PluteusWeb, :html

  import Phoenix.LiveView, only: [push_event: 3, put_flash: 3]

  alias Pluteus.Playback
  alias Pluteus.Surfaces.Registry, as: Surfaces
  alias PluteusWeb.Members
  alias PluteusWeb.Performance.Charts
  alias PluteusWeb.Performance.Figures
  alias PluteusWeb.TransportLive
  alias PluteusWeb.Words

  attr :id, :string, required: true
  attr :position, :integer, required: true
  attr :of, :integer, required: true
  attr :nouns, :any, required: true, doc: "the word for one and for several"
  attr :previous, :string, required: true, doc: "where the one before is, or nil"
  attr :next, :string, required: true, doc: "where the one after is, or nil"
  attr :disabled, :boolean, default: false

  def steps(assigns) do
    {one, several} = assigns.nouns
    assigns = assign(assigns, one: one, all: Figures.counted(assigns.of, one, several))

    ~H"""
    <nav id={@id} aria-label={"Other #{elem(@nouns, 1)}"} class="flex items-center gap-2">
      <span id={"#{@id}-said"} class="me-1 text-body-sm tabular-nums text-on-surface-muted">
        {Words.figures(@position)} of {@all}
      </span>
      <.step
        id={"#{@id}-previous"}
        to={@previous}
        disabled={@disabled}
        label={"Previous #{@one}"}
        glyph="hero-chevron-left-mini"
      />
      <.step
        id={"#{@id}-next"}
        to={@next}
        disabled={@disabled}
        label={"Next #{@one}"}
        glyph="hero-chevron-right-mini"
      />
    </nav>
    """
  end

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :disabled, :boolean, required: true
  attr :label, :string, required: true
  attr :glyph, :string, required: true

  defp step(assigns) do
    ~H"""
    <.button
      :if={@to && !@disabled}
      id={@id}
      patch={@to}
      aria-label={@label}
      title={@label}
      class="min-w-control-height !px-0"
    >
      <.icon name={@glyph} />
    </.button>
    <.button
      :if={!@to or @disabled}
      type="button"
      id={@id}
      disabled
      aria-label={@label}
      class="min-w-control-height !px-0"
    >
      <.icon name={@glyph} />
    </.button>
    """
  end

  @done "last-decided"

  attr :notice, :map, default: nil, doc: "what was said, and where what it made is opened"

  def done(assigns) do
    assigns = assign(assigns, :id, @done)

    ~H"""
    <div
      :if={@notice}
      id={@id}
      tabindex="-1"
      class={[Charts.ground(), "flex flex-wrap items-center gap-3 px-4 py-2"]}
    >
      <.icon name="hero-check-circle-micro" class="shrink-0 text-on-surface-muted" />
      <p class="min-w-0 grow basis-48 break-words text-body-sm text-on-surface-strong">
        {@notice.said}
      </p>
      <.button :if={@notice.at} id={"#{@id}-open"} navigate={@notice.at} class="shrink-0">
        {@notice.opened}
      </.button>
    </div>
    """
  end

  @doc "Moves focus to what was decided last."
  @spec focus_done(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def focus_done(socket), do: push_event(socket, "focus-entry", %{id: @done})

  attr :id, :string, required: true
  attr :work_id, :string, required: true
  attr :manifestation_id, :string, required: true, doc: "the copy of the work this opens"
  attr :category, :string, required: true
  attr :name, :string, required: true
  attr :labelled, :boolean, default: false, doc: "whether its verb is written beside its glyph"

  def open(assigns) do
    drawn? = assigns.category in Surfaces.drawn_categories()
    verb = if drawn?, do: Members.verb(assigns.category), else: "Open"

    assigns =
      assign(assigns,
        heard?: drawn? and heard?(assigns.category),
        to: opened_at(assigns, verb),
        verb: verb,
        glyph: glyph(verb),
        said: "#{verb} #{Words.isolated(assigns.name)}"
      )

    ~H"""
    <.button
      :if={@heard?}
      type="button"
      id={@id}
      phx-click="play"
      phx-value-copy={@manifestation_id}
      aria-label={@said}
      title={@said}
      variant={if @labelled, do: "subtle", else: "bare"}
      class={["shrink-0", !@labelled && "min-w-control-height !px-0"]}
    >
      <.icon name={@glyph} /><span :if={@labelled}>{@verb}</span>
    </.button>
    <.button
      :if={!@heard?}
      id={@id}
      href={@to}
      target="_blank"
      aria-label={@said}
      title={@said}
      variant={if @labelled, do: "subtle", else: "bare"}
      class={["shrink-0", !@labelled && "min-w-control-height !px-0"]}
    >
      <.icon :if={!@labelled or @verb != "Open"} name={@glyph} /><span :if={@labelled}>{@verb}</span>
    </.button>
    """
  end

  @doc "Whether opening a work of a category opens the copy named, not whichever the work would show."
  @spec names_copy?(String.t()) :: boolean()
  def names_copy?(category) do
    category in Surfaces.drawn_categories() and
      (heard?(category) or Surfaces.category_presentation(category)["primary_surface"] == "reader")
  end

  defp heard?(category), do: Members.verb(category) == "Play" and not Surfaces.watched?(category)

  defp opened_at(%{work_id: work_id}, "Play"), do: ~p"/works/#{work_id}/play?playing=true"

  defp opened_at(%{work_id: work_id, manifestation_id: copy}, "Read"),
    do: ~p"/works/#{work_id}/read?#{[held: copy]}"

  defp opened_at(%{work_id: work_id}, "View"), do: ~p"/works/#{work_id}/view"
  defp opened_at(%{work_id: work_id}, "Open"), do: ~p"/works/#{work_id}"

  defp glyph("Play"), do: "hero-play-micro"
  defp glyph("Read"), do: "hero-book-open-micro"
  defp glyph("View"), do: "hero-photo-micro"
  defp glyph("Open"), do: "hero-chevron-right-micro"

  @doc "Plays one of the copies a page shows on the device it is open on."
  @spec play(Phoenix.LiveView.Socket.t(), Ecto.UUID.t(), [Ecto.UUID.t()]) ::
          Phoenix.LiveView.Socket.t()
  def play(%{assigns: %{device_id: nil}} = socket, _copy, _shown),
    do: put_flash(socket, :error, "Not enrolled")

  def play(%{assigns: assigns} = socket, copy, shown) do
    if copy in shown do
      :ok = Playback.play_copy(assigns.principal_id, assigns.device_id, copy)
      :ok = TransportLive.announce(assigns.principal_id)
      socket
    else
      put_flash(socket, :error, "No longer held")
    end
  end

  attr :id, :string, required: true
  attr :said, :string, default: nil, doc: "what is being done, or nil where nothing is"

  def pending(assigns) do
    ~H"""
    <p
      :if={@said}
      id={@id}
      class="flex items-center gap-2 text-body-sm text-on-surface-muted"
    >
      <.icon name="hero-arrow-path-micro" class="shrink-0" />
      {@said}
    </p>
    """
  end
end
