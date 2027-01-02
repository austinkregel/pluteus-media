defmodule PluteusWeb.AccountLive do
  @moduledoc "What a principal signs apps in with: its username and its app passwords."

  use PluteusWeb, :surface

  alias Pluteus.Administration
  alias Pluteus.Authorization
  alias Pluteus.Catalog.Profile
  alias Pluteus.Principals
  alias Pluteus.Principals.Principal
  alias PluteusWeb.Chrome
  alias PluteusWeb.Interface

  @impl Phoenix.LiveView
  def mount(_params, session, socket) do
    profile = %Profile{language: session["language"], assigner_id: session["assigner_id"]}
    principal = %Principal{} = Principals.get_principal(socket.assigns.principal_id)

    {:ok,
     socket
     |> assign(:page_title, "Account")
     |> assign(:principal_name, Interface.principal_name(principal.id, profile))
     |> assign(:identity, Interface.identity(principal.id, profile))
     |> assign(:library, Chrome.library())
     |> assign(:continuing, Chrome.continuing(principal.id, profile))
     |> assign(:contexts, Map.fetch!(session, "contexts"))
     |> assign(:transport, Interface.transport(session))
     |> assign(:findings, Chrome.outstanding())
     |> assign(created: nil, closed: false, revoking: nil)
     |> acting_as(principal)
     |> asking_for_a_name()
     |> listing()}
  end

  @impl Phoenix.LiveView
  def handle_params(_params, uri, socket) do
    address = URI.to_string(%{URI.parse(uri) | path: nil, query: nil, fragment: nil})

    {:noreply, assign(socket, :address, address)}
  end

  @impl Phoenix.LiveView
  def handle_event("change-username", %{"principal" => %{"username" => username}}, socket) do
    case Principals.change_username(socket.assigns.principal, username) do
      {:ok, principal} ->
        {:noreply, socket |> acting_as(principal) |> put_flash(:info, "Username saved")}

      {:error, changeset} ->
        {:noreply, assign(socket, :username_form, to_form(changeset))}
    end
  end

  def handle_event("create", %{"app" => %{"name" => name} = params}, socket) do
    principal = socket.assigns.principal
    chosen = for operation <- offered(principal), params[operation] == "true", do: operation

    named = String.trim(name)

    case unnamed(named) ++ unchosen(chosen) do
      [] ->
        {:ok, granted} = Authorization.grant(principal, chosen)
        {:ok, created} = Principals.create_app_password(principal.id, named, granted)

        {:noreply, socket |> assign(:created, created) |> asking_for_a_name() |> listing()}

      errors ->
        {:noreply, assign(socket, :app_form, to_form(params, as: :app, errors: errors))}
    end
  end

  def handle_event("close", _params, socket),
    do: {:noreply, assign(socket, created: nil, closed: true)}

  def handle_event("ask-revoke", %{"device" => id}, socket),
    do: {:noreply, assign(socket, :revoking, id)}

  def handle_event("keep", _params, socket), do: {:noreply, assign(socket, :revoking, nil)}

  def handle_event("revoke", %{"device" => id}, socket) do
    principal = socket.assigns.principal
    {:ok, _revoked} = Administration.revoke_credential(principal, id, principal.id)

    {:noreply,
     socket
     |> assign(:revoking, nil)
     |> update(:created, &(&1 && &1.device.id != id && &1))
     |> listing()}
  end

  defp acting_as(socket, principal) do
    assign(socket,
      principal: principal,
      username_form: to_form(Principal.username_changeset(principal, %{}))
    )
  end

  defp asking_for_a_name(%{assigns: %{principal: principal}} = socket) do
    everything = Map.new(offered(principal), &{&1, "true"})

    assign(socket, :app_form, to_form(Map.put(everything, "name", ""), as: :app))
  end

  defp unnamed(""), do: [name: {"Needs a name", []}]
  defp unnamed(_named), do: []

  defp unchosen([]), do: [allows: {"Needs at least one", []}]
  defp unchosen(_chosen), do: []

  defp offered(principal),
    do: principal |> Authorization.grantable_to() |> Enum.map(&Atom.to_string/1)

  defp allowing(:read_catalog), do: "Read the library"
  defp allowing(:stream), do: "Play and download"
  defp allowing(:own_consumption), do: "Plays, stars and playlists"

  defp listing(socket) do
    assign(socket, :app_passwords, Principals.app_passwords_of(socket.assigns.principal.id))
  end

  @impl Phoenix.LiveView
  def render(assigns) do
    ~H"""
    <Chrome.shell
      identity={@identity}
      library={@library}
      continuing={@continuing}
      contexts={@contexts}
      findings={@findings}
      socket={@socket}
      transport={@transport}
      page="account"
    >
      <div id="account" class="mx-auto max-w-measure px-4 py-10 sm:px-6">
        <Layouts.flash_group flash={@flash} />

        <.header>
          Account
          <:actions>
            <.form for={%{}} id="sign-out-form" action={~p"/auth/sign-out"} method="post">
              <.button id="sign-out" type="submit">Sign out</.button>
            </.form>
          </:actions>
        </.header>

        <section aria-labelledby="username-heading" class="mb-8 rounded-md bg-surface-raised p-4">
          <h2 id="username-heading" class="text-body-md font-semibold text-on-surface-strong">
            Username
          </h2>
          <p class="mt-1 mb-4 text-body-sm text-on-surface-muted">
            Changing it signs out every app that uses it.
          </p>
          <.form for={@username_form} id="username-form" phx-submit="change-username">
            <.input
              field={@username_form[:username]}
              id="username"
              label="Username"
              maxlength={Principal.longest_username()}
              autocomplete="off"
              autocapitalize="none"
              spellcheck="false"
              dir="auto"
            />
            <.button id="username-save" type="submit">Save</.button>
          </.form>
        </section>

        <section
          id="presentation"
          aria-labelledby="presentation-heading"
          class="mb-8 scroll-mt-6 rounded-md bg-surface-raised p-4"
        >
          <h2
            id="presentation-heading"
            class="mb-4 text-body-md font-semibold text-on-surface-strong"
          >
            Presentation
          </h2>
          <Layouts.context_controls contexts={@contexts} at="account" />
        </section>

        <section aria-labelledby="app-passwords-heading" class="rounded-md bg-surface-raised p-4">
          <h2 id="app-passwords-heading" class="text-body-md font-semibold text-on-surface-strong">
            App passwords
          </h2>

          <.connection
            :if={!@created}
            id="connection"
            address={@address}
            username={@principal.username}
          />

          <div
            :if={@created}
            id="app-password-created"
            class={[
              "mt-4 rounded-md bg-surface-base p-4",
              "border-[length:var(--sys-border-width-component)] border-border-strong"
            ]}
          >
            <h3 class="text-body-md font-medium text-on-surface-strong">
              <bdi>{@created.device.label}</bdi>
            </h3>

            <.connection
              id="created-connection"
              address={@address}
              username={@principal.username}
            />

            <label for="app-password" class="mt-3 block text-body-sm text-on-surface-muted">
              App password
            </label>
            <div class="mt-1 flex flex-wrap items-center gap-2">
              <input
                id="app-password"
                type="text"
                readonly
                value={@created.password}
                autocomplete="off"
                spellcheck="false"
                phx-mounted={JS.focus()}
                class={[
                  "min-h-control-height min-w-0 grow basis-64 rounded-md bg-fill-subtle px-3",
                  "font-mono text-data text-on-surface-strong",
                  "border-[length:var(--sys-border-width-component)] border-border-strong"
                ]}
              />
              <.button
                id="app-password-copy"
                type="button"
                phx-hook="Copy"
                data-copies="app-password"
                data-says="app-password-copied"
              >
                Copy
              </.button>
              <span
                id="app-password-copied"
                role="status"
                phx-update="ignore"
                class="text-body-sm text-on-surface-muted"
              >
              </span>
            </div>
            <p class="mt-2 mb-4 text-body-sm text-on-surface-muted">
              Not shown again · also an API key
            </p>
            <.button id="app-password-done" type="button" phx-click="close">Done</.button>
          </div>

          <.form
            :if={!@created}
            for={@app_form}
            id="app-password-form"
            phx-submit="create"
            class="mt-6"
          >
            <.input
              field={@app_form[:name]}
              id="app-name"
              label="App and device"
              placeholder="Feishin on the laptop"
              maxlength="100"
              autocomplete="off"
              dir="auto"
              phx-mounted={@closed && JS.focus()}
            />
            <fieldset
              id="app-allows"
              aria-describedby={@app_form[:allows].errors != [] && "app-allows-refused"}
            >
              <legend class="text-body-sm text-on-surface-muted">Allows</legend>
              <.input
                :for={operation <- Authorization.grantable_to(@principal)}
                field={@app_form[operation]}
                id={"app-allows-#{operation}"}
                type="checkbox"
                label={allowing(operation)}
              />
              <div id="app-allows-refused" role="status">
                <p
                  :for={{said, _values} <- @app_form[:allows].errors}
                  class="mb-4 flex items-center gap-2 text-body-sm text-on-surface-strong"
                >
                  <.icon
                    name="hero-exclamation-circle-mini"
                    class="shrink-0 text-status-error"
                  />
                  {said}
                </p>
              </div>
            </fieldset>
            <.button id="app-password-create" type="submit">Create app password</.button>
          </.form>

          <ul
            :if={@app_passwords != []}
            id="app-passwords"
            class="mt-6 divide-y divide-border-subtle"
          >
            <li
              :for={held <- @app_passwords}
              id={"app-password-#{held.device_id}"}
              class="flex flex-wrap items-center gap-3 py-3"
            >
              <div class="min-w-0 grow">
                <p dir="auto" class="break-words text-body-md text-on-surface-strong">
                  {held.device.label}
                </p>
                <p class="text-body-sm text-on-surface-muted">
                  Created {Calendar.strftime(held.bound_at, "%-d %B %Y")}
                </p>
                <p
                  id={"app-password-allows-#{held.device_id}"}
                  class="text-body-sm text-on-surface-muted"
                >
                  {Enum.map_join(held.granted, " · ", &allowing/1)}
                </p>
              </div>

              <.button
                :if={@revoking != held.device_id}
                id={"ask-revoke-#{held.device_id}"}
                type="button"
                phx-click="ask-revoke"
                phx-value-device={held.device_id}
                aria-label={"Revoke #{PluteusWeb.Words.isolated(held.device.label)}"}
              >
                Revoke
              </.button>

              <div
                :if={@revoking == held.device_id}
                class="flex flex-wrap items-center gap-2"
                role="group"
                aria-label={"Revoke #{PluteusWeb.Words.isolated(held.device.label)}"}
              >
                <span class="text-body-sm text-on-surface-strong">Signs the app out.</span>
                <.button
                  id={"revoke-#{held.device_id}"}
                  type="button"
                  variant="strong"
                  phx-click="revoke"
                  phx-value-device={held.device_id}
                  phx-mounted={JS.focus()}
                >
                  Revoke
                </.button>
                <.button id={"keep-#{held.device_id}"} type="button" phx-click="keep">
                  Keep
                </.button>
              </div>
            </li>
          </ul>
        </section>
      </div>
    </Chrome.shell>
    """
  end

  attr :id, :string, required: true
  attr :address, :string, required: true
  attr :username, :string, required: true

  defp connection(assigns) do
    ~H"""
    <dl id={@id} class="mt-3 flex flex-col gap-1 text-body-sm">
      <div class="flex flex-wrap gap-x-3">
        <dt class="w-32 shrink-0 text-on-surface-muted">Server address</dt>
        <dd class="min-w-0 break-all font-mono text-data text-on-surface-strong">{@address}</dd>
      </div>
      <div class="flex flex-wrap gap-x-3">
        <dt class="w-32 shrink-0 text-on-surface-muted">Username</dt>
        <dd dir="auto" class="min-w-0 break-all font-mono text-data text-on-surface-strong">
          {@username}
        </dd>
      </div>
    </dl>
    """
  end
end
