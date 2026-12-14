defmodule Pluteus.Principals.Principal do
  @moduledoc """
  An identity that uses the system.

  LRM's agent, person and collective agent describe entities referenced *by*
  content. A principal is a different thing: who is looking. §10.1 places it
  outside LRM, so a principal is not a res and cannot be named, credited, or
  made the subject of a work.

  `person_id` is the optional bridge between the two. The deployment itself acts
  as a principal and corresponds to no person, and a person who appears in
  household media and assigns names but holds no login is an agent and no
  principal. Both cases have to be representable, so the link is nullable and
  neither side implies the other.

  `username` is what a principal types beside an app password (spec-07 §3.2). It is
  unique whatever its case, its principal may change it, and nothing refers to a
  principal by it. The System principal signs in nowhere and has none.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Res

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "principals" do
    field :role, :string
    field :username, :string

    belongs_to :person, Res, define_field: false
    field :person_id, UUIDv7
    field :person_kind, Ecto.Enum, values: Res.kinds()
    field :retired_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @roles ~w(system administrator member)

  @doc """
  The roles spec-06 §6.1 defines. Their permissions are normative, so the set
  changes only with a release.
  """
  @spec roles() :: [String.t()]
  def roles, do: @roles

  def changeset(principal, attrs) do
    principal
    |> cast(attrs, [:id, :role, :person_id, :person_kind])
    |> username(attrs)
    |> validate_required([:role])
    |> validate_inclusion(:role, @roles)
    |> check_constraint(:role, name: :role_must_be_known)
    |> unique_constraint(:role, name: :principals_one_system_index)
    |> check_constraint(:person_id, name: :person_link_is_whole)
    |> check_constraint(:person_kind, name: :principal_stands_for_a_person)
    |> unique_constraint(:person_id)
    |> foreign_key_constraint(:person_id)
  end

  @doc """
  A principal taking a username in place of the one it has.
  """
  def username_changeset(principal, attrs) do
    principal |> username(attrs) |> validate_required([:username], message: "can't be empty")
  end

  @longest_username 64

  @doc """
  The most characters a username may have.
  """
  @spec longest_username() :: pos_integer()
  def longest_username, do: @longest_username

  defp username(principal, attrs) do
    principal
    |> cast(attrs, [:username])
    |> update_change(:username, &(&1 && String.trim(&1)))
    |> validate_format(:username, ~r/^\S+$/u, message: "can't contain spaces")
    |> validate_length(:username,
      max: @longest_username,
      message: "can't be longer than %{count} characters"
    )
    |> unique_constraint(:username,
      name: :principals_username_index,
      message: "is already taken"
    )
    |> check_constraint(:username,
      name: :username_is_one_word,
      message: "can't contain spaces"
    )
  end
end
