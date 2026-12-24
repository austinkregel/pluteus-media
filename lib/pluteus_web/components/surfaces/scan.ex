defmodule PluteusWeb.Surfaces.Scan do
  @moduledoc "The scan surface: a scanned page beside the text read from it."

  use PluteusWeb, :html

  alias PluteusWeb.Absence
  alias PluteusWeb.Surfaces.Medium
  alias PluteusWeb.Surfaces.Reader
  alias PluteusWeb.Surfaces.Viewer

  attr :name, :string, required: true
  attr :category, :string, required: true
  attr :borne, :any, required: true
  attr :viewed, :map, required: true, doc: "the picture, its widths, or nil with no file"

  attr :transcript, :any,
    required: true,
    doc: "the text read from the scan, as `Pluteus.Reading.read/1` answers"

  def surface(assigns) do
    ~H"""
    <div class="flex w-full flex-1 flex-col">
      <Medium.band name={@name} category={@category} />

      <div class="flex flex-1 flex-col gap-4 lg:flex-row">
        <div class="flex min-w-0 flex-1 items-start p-4 sm:p-6">
          <Viewer.picture name={@name} category={@category} borne={@borne} viewed={@viewed} />
        </div>

        <section
          id="scan-transcript"
          aria-labelledby="scan-transcript-heading"
          class={[
            "flex w-full shrink-0 flex-col items-start gap-2 p-4 lg:w-96",
            "border-s-[length:var(--sys-border-width-hairline)] border-border-subtle"
          ]}
        >
          <h2
            id="scan-transcript-heading"
            class="text-caption uppercase tracking-wide text-on-surface-muted"
          >
            Transcript
          </h2>
          <.transcript transcript={@transcript} />
        </section>
      </div>
    </div>
    """
  end

  attr :transcript, :any, required: true

  defp transcript(%{transcript: {:read, reading}} = assigns) do
    assigns = assign(assigns, :text, Enum.join(reading.divisions, "\n\n"))

    ~H"""
    <p
      id="scan-transcript-text"
      dir="auto"
      class="whitespace-pre-wrap text-body-md text-on-surface-strong"
      phx-no-format
    >{@text}</p>
    """
  end

  defp transcript(%{transcript: {:absent, "attempted_failed", why}} = assigns) do
    assigns = assign(assigns, :why, why)

    ~H"""
    <Reader.failure id="scan-transcript-absence" why={@why} />
    """
  end

  defp transcript(%{transcript: {:absent, state}} = assigns) do
    assigns = assign(assigns, :state, state)

    ~H"""
    <p id="scan-transcript-absence" class="text-body-md">
      <Absence.statement state={@state} />
    </p>
    """
  end
end
