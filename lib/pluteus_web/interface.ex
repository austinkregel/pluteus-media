defmodule PluteusWeb.Interface do
  @moduledoc """
  What every rendered surface needs from the request it was reached by.

  Three things:

  **The session a LiveView mounts from.** `session/1` is the shape every interface
  LiveView reads: the principal the request established, the resolution profile the
  request resolved, the context intents the chrome's controls render their pressed state
  from, and the device the browser is.

  The device may be absent. A LiveView cannot mint one, as a socket is not the request
  that holds the cookie.

  The contexts travel in the session, so the controls state the person's choice in the
  first paint.

  **The layout, the flash and the forgery token** are put on the connection by `prepare/1`,
  on the way to a render. The `:api` pipeline carries none of them: it answers the
  representation for the same URI.

  **The name the chrome states the principal by** (§14.1), resolved by `principal_name/2`.
  """

  import Phoenix.Controller, only: [fetch_flash: 2, protect_from_forgery: 2, put_root_layout: 2]

  alias Phoenix.LiveView.Router, as: LiveRouter
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias PluteusWeb.Contexts
  alias PluteusWeb.Native

  @doc """
  The session shape every interface LiveView mounts from.

  Every value here is the principal's or the device's, not the page's. It is built once,
  by the request that establishes the socket; a live navigation to another surface does
  not build it again. Values that belong to an address are read from the address in
  `handle_params`.
  """
  @spec session(Plug.Conn.t()) :: %{String.t() => term()}
  def session(conn) do
    profile = Native.profile(conn)

    %{
      "principal_id" => conn.assigns.principal.id,
      "language" => profile.language,
      "assigner_id" => profile.assigner_id,
      "contexts" => Contexts.held_by(conn.assigns.principal),
      "device_id" => conn.assigns[:device_id],
      "device_revoked" => conn.assigns[:device_revoked]
    }
  end

  @doc """
  The session the player mounts from.

  The player is rendered sticky, and takes this session rather than the surface's.
  """
  @spec transport(%{String.t() => term()}) :: %{String.t() => term()}
  def transport(session) do
    Map.take(session, ~w(principal_id language assigner_id device_id device_revoked))
  end

  @doc """
  The name the chrome states the principal by (§14.1): the name of the principal's person,
  resolved under the profile, as text. Nil when the principal has no person, or the
  profile may not see that person's name.
  """
  @spec principal_name(Ecto.UUID.t(), Profile.t()) :: String.t() | nil
  def principal_name(principal_id, %Profile{} = profile) do
    case Repo.get!(Principal, principal_id) do
      %Principal{person_id: nil} ->
        nil

      %Principal{person_id: person} ->
        case Resolution.resolve_many([person], profile) do
          %{^person => nomen} -> nomen.nomen_string
          %{} -> nil
        end
    end
  end

  @doc """
  Puts the root layout and the flash on a connection that is about to render a surface.
  """
  @spec prepare(Plug.Conn.t()) :: Plug.Conn.t()
  def prepare(conn) do
    conn
    |> fetch_flash([])
    |> LiveRouter.fetch_live_flash([])
    |> protect_from_forgery([])
    |> put_root_layout(html: {PluteusWeb.Layouts, :root})
  end
end
