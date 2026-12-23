defmodule PluteusWeb.Surfaces.Viewer do
  @moduledoc "The viewer: the surface one photograph is looked at on."

  use PluteusWeb, :html

  alias Pluteus.Ingest.FindingWords
  alias Pluteus.Presentation.Geometry
  alias PluteusWeb.Absence
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Words

  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :borne, :any, required: true

  attr :viewed, :map, required: true, doc: "the picture, its widths, or nil with no file"

  attr :facts, :list, required: true

  attr :place, :map, required: true, doc: "where the photograph was taken"

  def surface(assigns) do
    ~H"""
    <div class="flex w-full flex-1 flex-col">
      <Medium.band name={@name} category={@category} />

      <div class="flex flex-1 flex-col gap-4 lg:flex-row">
        <div class="flex min-w-0 flex-1 items-start p-4 sm:p-6">
          <.picture name={@name} category={@category} borne={@borne} viewed={@viewed} />
        </div>

        <.beside facts={@facts} place={@place} />
      </div>
    </div>
    """
  end

  @doc "A picture at every width made, or its absence, in the box its shape reserves."
  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :borne, :any, required: true
  attr :viewed, :map, required: true, doc: "the picture, its widths, or nil with no file"

  def picture(assigns) do
    assigns
    |> assign(:reserved, reserved(assigns.borne, assigns.category))
    |> drawn()
  end

  attr :name, :string, required: true
  attr :borne, :any, required: true
  attr :viewed, :map, required: true
  attr :reserved, :any, required: true

  defp drawn(%{viewed: nil} = assigns) do
    ~H"""
    <div
      id="viewer-absent"
      class={[
        "flex w-full items-center justify-center rounded-md p-10",
        "border-[length:var(--sys-border-width-component)] border-border-strong",
        "bg-surface-raised"
      ]}
      style={@reserved && "aspect-ratio: #{@reserved}"}
    >
      <p class="text-body-md text-on-surface-muted">No file</p>
    </div>
    """
  end

  defp drawn(%{viewed: %{picture: %{state: {:held, _asset}}}} = assigns) do
    ~H"""
    <div
      id="viewer-picture"
      class={[
        "w-full overflow-hidden rounded-md",
        "border-[length:var(--sys-border-width-hairline)] border-border-subtle",
        "bg-surface-base"
      ]}
      style={@reserved && "aspect-ratio: #{@reserved}"}
    >
      <img
        id="viewer-image"
        src={@viewed.picture.at}
        srcset={srcset(@borne, @viewed.widths)}
        sizes="(min-width: 1024px) 70vw, 100vw"
        alt={@name}
        class="size-full object-contain"
      />
    </div>
    """
  end

  defp drawn(%{viewed: %{picture: %{state: {:absent, state}}, failure: failure}} = assigns) do
    assigns =
      assign(assigns, state: state, happened: failure && FindingWords.of(failure).happened)

    ~H"""
    <div
      id="viewer-picture-absent"
      data-state={@state}
      class={[
        "flex w-full flex-col items-center justify-center gap-2 rounded-md p-10",
        "border-[length:var(--sys-border-width-component)] border-border-strong",
        "bg-surface-raised text-body-md text-on-surface-muted"
      ]}
      style={@reserved && "aspect-ratio: #{@reserved}"}
    >
      <span class="flex items-center gap-2">
        <.icon name={Absence.glyph(@state)} /> Picture: {Absence.words(@state)}
      </span>
      <span :if={@happened} id="viewer-picture-why">{@happened}</span>
    </div>
    """
  end

  defp srcset(borne, widths) do
    Enum.map_join(widths, ", ", fn profile ->
      "#{~p"/manifestations/#{borne}/presentation/#{profile["name"]}"} #{profile["width"]}w"
    end)
  end

  attr :facts, :list, required: true
  attr :place, :map, required: true

  defp beside(assigns) do
    ~H"""
    <aside
      id="viewer-facts"
      aria-label="Facts"
      class={[
        "flex w-full shrink-0 flex-col gap-4 p-4 lg:w-88",
        "border-s-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <dl class="flex flex-col gap-4">
        <div :for={{label, said} <- @facts} class="flex flex-col gap-1">
          <dt class="text-caption uppercase text-on-surface-muted">{label}</dt>
          <dd class="text-body-sm text-on-surface-strong">{said}</dd>
        </div>

        <div
          :for={captured <- @place.captured}
          id={"viewer-place-#{captured.place_id}"}
          class="flex flex-col gap-1"
        >
          <dt class="text-caption uppercase text-on-surface-muted">Taken in</dt>
          <dd class="text-body-sm text-on-surface-strong"><.names said={captured.said} /></dd>
          <dd class="text-caption text-on-surface-muted">{who_said(captured.provenance)}</dd>
          <dd>
            <.button
              :if={captured.provenance == :automatic}
              id={"viewer-wrong-place-#{captured.place_id}"}
              variant="bare"
              phx-click="reject-place"
              phx-value-place={captured.place_id}
            >
              Not here
            </.button>
            <.button
              :if={captured.undo}
              id={"viewer-undo-#{captured.undo}"}
              variant="bare"
              phx-click="reconsider-place"
              phx-value-candidate={captured.undo}
            >
              Undo
            </.button>
          </dd>
        </div>

        <div :if={@place.absent} id="viewer-place-absent" class="flex flex-col gap-1">
          <dt class="text-caption uppercase text-on-surface-muted">Taken in</dt>
          <dd class="text-body-sm"><Absence.statement state={@place.absent} /></dd>
        </div>
      </dl>

      <section
        :for={proposed <- @place.proposed}
        id={"viewer-proposed-place-#{proposed.candidate_id}"}
        aria-label={"Possibly taken in #{Enum.map_join(proposed.said, ", ", &Words.isolated/1)}"}
        class="flex flex-col gap-2"
      >
        <p class="text-body-sm text-on-surface-strong">
          Possibly taken in <.names said={proposed.said} />
        </p>

        <div class="flex gap-2">
          <.button
            id={"viewer-taken-here-#{proposed.candidate_id}"}
            phx-click="decide-place"
            phx-value-candidate={proposed.candidate_id}
            phx-value-decision="taken-here"
          >
            Taken here
          </.button>
          <.button
            id={"viewer-not-here-#{proposed.candidate_id}"}
            variant="bare"
            phx-click="decide-place"
            phx-value-candidate={proposed.candidate_id}
            phx-value-decision="not-here"
          >
            Not here
          </.button>
        </div>
      </section>

      <section
        :for={declined <- @place.declined}
        id={"viewer-declined-place-#{declined.candidate_id}"}
        aria-label={"Not taken in #{Enum.map_join(declined.said, ", ", &Words.isolated/1)}"}
        class="flex flex-col gap-1"
      >
        <p class="text-body-sm text-on-surface-strong">
          Not taken in <.names said={declined.said} />
        </p>
        <p class="text-caption text-on-surface-muted">Said by the household</p>
        <div>
          <.button
            id={"viewer-undo-#{declined.candidate_id}"}
            variant="bare"
            phx-click="reconsider-place"
            phx-value-candidate={declined.candidate_id}
          >
            Undo
          </.button>
        </div>
      </section>
    </aside>
    """
  end

  attr :said, :list, required: true

  defp names(assigns) do
    ~H"""
    <span :for={{name, index} <- Enum.with_index(@said)} phx-no-format><bdi>{name}</bdi>{if index < length(@said) - 1, do: ", "}</span>
    """
  end

  defp who_said(:automatic), do: "Matched automatically"
  defp who_said(:local), do: "Confirmed by the household"

  defp reserved(nil, category), do: Geometry.reserve(nil, category)

  defp reserved(borne, category) do
    Geometry.reserve(Geometry.for_res([borne])[borne], category)
  end
end
