defmodule PluteusWeb.NoticesLive do
  @moduledoc """
  The third-party notices, and the published data the household holds a copy of.

  Annex A.8.1 puts half of the glyph set's licence obligation beside the vendored files
  and the other half "in the interface's third-party notices", and a publisher whose data
  is held may require its credit be shown where the data is used ([spec-05] §6.4). So this
  is a surface of the interface, reached from the chrome on every other one, rather than a
  page beside it.

  It is in the same live session as every other surface, so reaching it is a live
  navigation and what is playing keeps playing. The notices are the household's rather
  than a principal's, and every member is shown the same ones.
  """

  use PluteusWeb, :surface

  alias Pluteus.Catalog.Profile
  alias PluteusWeb.Chrome
  alias PluteusWeb.Interface
  alias PluteusWeb.Notices

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}

    {:ok,
     socket
     |> assign(:page_title, "Third-party notices")
     |> assign(:principal_name, Interface.principal_name(socket.assigns.principal_id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:findings, Chrome.outstanding())
     |> assign(:notices, Notices.all())
     |> assign(:corpora, Notices.corpora())}
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      principal_name={@principal_name}
      contexts={@contexts}
      findings={@findings}
      socket={@socket}
      transport={@transport}
    >
      <div id="notices" class="mx-auto max-w-measure px-4 py-10 sm:px-6">
        <Layouts.flash_group flash={@flash} />

        <.header>
          Third-party notices
          <:subtitle>
            The material vendored into this repository, and what each one's licence requires.
            A dependency the build resolves is not listed: its licence travels in its own
            package, while what is committed here is redistributed by this repository.
          </:subtitle>
        </.header>

        <%!-- A link or a path is one unbroken word, so each may break anywhere: at 320px
              the longest is wider than the card, and a licence read by scrolling both ways
              is the reflow §4.2 forbids. --%>
        <article :for={notice <- @notices} class="mb-8 rounded-md bg-surface-raised p-4">
          <h2 class="text-title-sm font-medium text-on-surface-strong">
            {notice.name} {notice.version}
          </h2>
          <p class="mt-1 text-body-sm text-on-surface-muted">{notice.what}</p>
          <dl class="mt-3 flex flex-col gap-1 text-body-sm">
            <div class="flex gap-3">
              <dt class="w-20 shrink-0 text-on-surface-muted">Source</dt>
              <dd class="min-w-0 break-all">
                <a class="text-on-surface-strong underline" href={notice.source}>
                  {notice.source}
                </a>
              </dd>
            </div>
            <div class="flex gap-3">
              <dt class="w-20 shrink-0 text-on-surface-muted">Vendored</dt>
              <dd class="min-w-0 break-all font-mono text-data text-on-surface-strong">
                {notice.vendored}
              </dd>
            </div>
          </dl>
          <pre class="mt-3 overflow-x-auto rounded-md bg-surface-base p-3 font-mono text-data whitespace-pre-wrap text-on-surface-strong">{notice.licence}</pre>
        </article>

        <section :if={@corpora != []} id="notices-corpora" class="mt-12">
          <.header>
            Data held locally
            <:subtitle>
              Published data this household keeps a copy of, so that what it is asked never
              leaves the house. Each is credited as its publisher's terms require.
            </:subtitle>
          </.header>

          <article
            :for={corpus <- @corpora}
            id={"notices-corpus-#{corpus.key}"}
            class="mb-8 rounded-md bg-surface-raised p-4"
          >
            <h2 class="text-title-sm font-medium text-on-surface-strong">{corpus.name}</h2>
            <p class="mt-1 text-body-sm text-on-surface-muted">{corpus.what}</p>
            <p
              :if={corpus.statement}
              id={"notices-corpus-#{corpus.key}-statement"}
              class="mt-3 text-body-md text-on-surface-strong"
            >
              {corpus.statement}
            </p>
            <dl class="mt-3 flex flex-col gap-1 text-body-sm">
              <div class="flex gap-3">
                <dt class="w-20 shrink-0 text-on-surface-muted">Source</dt>
                <dd class="min-w-0 break-all">
                  <a class="text-on-surface-strong underline" href={corpus.link}>{corpus.link}</a>
                </dd>
              </div>
              <div class="flex gap-3">
                <dt class="w-20 shrink-0 text-on-surface-muted">Licence</dt>
                <dd class="min-w-0">
                  <a class="text-on-surface-strong underline" href={corpus.licence_link}>
                    {corpus.licence}
                  </a>
                </dd>
              </div>
              <div class="flex gap-3">
                <dt class="w-20 shrink-0 text-on-surface-muted">Snapshot</dt>
                <dd class="font-mono text-data text-on-surface-strong">{corpus.snapshot}</dd>
              </div>
            </dl>
          </article>
        </section>
      </div>
    </Chrome.shell>
    """
  end
end
