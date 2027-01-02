defmodule PluteusWeb.Native do
  @moduledoc "What the native API's controllers share: paths, profiles, paging and writes."

  import Plug.Conn

  alias Pluteus.Actor
  alias Pluteus.Catalog.Profile
  alias Pluteus.Preferences
  alias Pluteus.Preferences.Registry
  alias PluteusWeb.Problem

  @paths %{
    work: "works",
    expression: "expressions",
    manifestation: "manifestations",
    item: "items",
    digital_item: "digital-items",
    asset: "assets",
    person: "persons",
    collective_agent: "collective-agents",
    artist: "artists",
    place: "places",
    time_span: "time-spans",
    nomen: "nomens",
    address: "addresses",
    annotation: "annotations"
  }

  @collections Map.values(@paths)
  @household_lists ~w(changes platform-events findings)

  @default_limit 50
  @maximum_limit 500

  @interface_kinds ~w(
    work expression manifestation item digital_item
    person collective_agent artist place time_span address
  )a

  @doc "Every res kind the native API serves, with the path it is served under."
  @spec paths() :: %{atom() => String.t()}
  def paths, do: @paths

  @doc "The kind an entity URI's path segments name, or nil where they name no entity URI."
  @spec kind_at([String.t()]) :: atom() | nil
  def kind_at([path, _id]) do
    Enum.find_value(@paths, fn {kind, segment} -> segment == path and kind end)
  end

  def kind_at(_not_an_entity_uri), do: nil

  @doc "The kind whose collection a path names, or nil where it names none."
  @spec collection_at([String.t()]) :: atom() | nil
  def collection_at([path]) do
    Enum.find_value(@paths, fn {kind, segment} -> segment == path and kind end)
  end

  def collection_at(_not_a_collection), do: nil

  @doc "The operation an app password must grant to make a request, or nil where none opens it."
  @spec opened_by(String.t(), [String.t()]) :: atom() | nil
  def opened_by("GET", ["assets", _id, "content"]), do: :stream

  def opened_by("GET", [path]) when path in @household_lists, do: :read_catalog
  def opened_by("GET", ["findings", _id]), do: :read_catalog
  def opened_by("GET", ["findings", _id, "picture"]), do: :read_catalog

  def opened_by("GET", [collection | within]) when collection in @collections,
    do: if(readable?(within), do: :read_catalog)

  def opened_by(_method, _path), do: nil

  defp readable?([]), do: true
  defp readable?([_id]), do: true
  defp readable?([_id, "presentation", _profile]), do: true
  defp readable?([_id, "presentation", _profile, _page]), do: true
  defp readable?([_id, "iiif", "info.json"]), do: true
  defp readable?([_id, "iiif", _region, _size, _rotation, _quality]), do: true
  defp readable?(_another_path), do: false

  @doc "The path segments the primary surfaces are addressed at, beneath a work."
  @spec surfaces() :: [String.t()]
  defdelegate surfaces(), to: Pluteus.Surfaces.Registry

  @doc "The one kind that is served under no path."
  @spec addressless() :: [atom()]
  def addressless, do: [:res]

  @doc "Whether a kind answers with the interface where a request asks for one."
  @spec negotiates?(atom()) :: boolean()
  def negotiates?(kind), do: kind in @interface_kinds

  @doc "The resolution profile a request reads names with."
  @spec profile(Plug.Conn.t()) :: Profile.t()
  def profile(conn) do
    %Profile{
      language: language(conn),
      assigner_id: conn.params["assigner"] || conn.assigns.principal.person_id
    }
  end

  defp language(conn) do
    named =
      case Map.fetch(conn.params, "language") do
        {:ok, ""} -> Registry.empty_request("language")
        {:ok, range} -> range
        :error -> Preferences.held(conn.assigns.principal.id, "language")
      end

    if named == Registry.reserved("language"), do: nil, else: named
  end

  @doc "The limit and the identifier a collection request continues after."
  @spec page(Plug.Conn.t()) :: {:ok, pos_integer(), Ecto.UUID.t() | nil} | {:error, String.t()}
  def page(conn) do
    with {:ok, limit} <- limit(conn.params["limit"]),
         {:ok, after_id} <- after_id(conn.params["after"]) do
      {:ok, limit, after_id}
    end
  end

  @doc "A page size as a request gives it, or the default where it gives none."
  @spec limit(String.t() | nil) :: {:ok, pos_integer()} | {:error, String.t()}
  def limit(nil), do: {:ok, @default_limit}

  def limit(value) do
    case Integer.parse(value) do
      {limit, ""} when limit in 1..@maximum_limit -> {:ok, limit}
      _other -> {:error, "limit must be a whole number from 1 to #{@maximum_limit}"}
    end
  end

  defp after_id(nil), do: {:ok, nil}

  defp after_id(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, "after must be an identifier"}
    end
  end

  @doc "Runs a write attributed to the requesting principal, answering a refusal as a problem."
  @spec write(Plug.Conn.t(), (-> {:ok, term()} | {:error, term()}), (Plug.Conn.t(), term() ->
                                                                       Plug.Conn.t())) ::
          Plug.Conn.t()
  def write(conn, fun, respond) do
    case Actor.as(conn.assigns.principal.id, fun) do
      {:ok, result} -> respond.(conn, result)
      {:error, %Ecto.Changeset{} = changeset} -> refused(conn, changeset_errors(changeset))
      {:error, reason} -> refused(conn, %{reason: inspect(reason)})
    end
  end

  defp refused(conn, detail) do
    Problem.send(conn, 422, %{
      type: Problem.type("constraint"),
      title: "constraint",
      detail: detail
    })
  end

  defp changeset_errors(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      text =
        Enum.reduce(opts, message, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)

      case opts[:constraint_name] do
        nil -> %{message: text}
        constraint -> %{message: text, constraint: constraint}
      end
    end)
  end

  @spec invalid(Plug.Conn.t(), String.t()) :: Plug.Conn.t()
  def invalid(conn, detail),
    do:
      Problem.send(conn, 400, %{
        type: Problem.type("invalid-request"),
        title: "invalid-request",
        detail: detail
      })

  @spec not_found(Plug.Conn.t()) :: Plug.Conn.t()
  def not_found(conn),
    do: Problem.send(conn, 404, %{type: Problem.type("not-found"), title: "not-found"})

  @spec created(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def created(conn, body), do: conn |> put_status(201) |> Phoenix.Controller.json(body)
end
