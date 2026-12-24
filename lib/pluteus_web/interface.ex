defmodule PluteusWeb.Interface do
  @moduledoc "What every rendered surface needs from the request it was reached by."

  import Phoenix.Controller, only: [fetch_flash: 2, protect_from_forgery: 2, put_root_layout: 2]

  alias Phoenix.LiveView.Router, as: LiveRouter
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Principals.Principal
  alias Pluteus.Repo
  alias PluteusWeb.Contexts
  alias PluteusWeb.Native

  @doc "The session shape every interface LiveView mounts from."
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

  @doc "The session the player mounts from."
  @spec transport(%{String.t() => term()}) :: %{String.t() => term()}
  def transport(session) do
    Map.take(session, ~w(principal_id language assigner_id device_id device_revoked))
  end

  @doc "The name the chrome states the principal by, as text, or nil."
  @spec principal_name(Ecto.UUID.t(), Profile.t()) :: String.t() | nil
  def principal_name(principal_id, %Profile{} = profile) do
    Principal |> Repo.get!(principal_id) |> person_name(profile)
  end

  @doc "Who the chrome says is signed in: their person's name, their username and their role."
  @spec identity(Ecto.UUID.t(), Profile.t()) :: %{
          name: String.t() | nil,
          username: String.t() | nil,
          role: String.t()
        }
  def identity(principal_id, %Profile{} = profile) do
    principal = Repo.get!(Principal, principal_id)

    %{name: person_name(principal, profile), username: principal.username, role: principal.role}
  end

  defp person_name(%Principal{person_id: nil}, _profile), do: nil

  defp person_name(%Principal{person_id: person}, profile) do
    case Resolution.resolve_many([person], profile) do
      %{^person => nomen} -> nomen.nomen_string
      %{} -> nil
    end
  end

  @doc "Puts the root layout and the flash on a connection that is about to render a surface."
  @spec prepare(Plug.Conn.t()) :: Plug.Conn.t()
  def prepare(conn) do
    conn
    |> fetch_flash([])
    |> LiveRouter.fetch_live_flash([])
    |> protect_from_forgery([])
    |> put_root_layout(html: {PluteusWeb.Layouts, :root})
  end
end
