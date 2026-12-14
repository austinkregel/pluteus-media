defmodule Pluteus.Events.PlatformEvent do
  @moduledoc """
  Events about the holdings: spec-01 §11.2's platform class.

  Acquired, placed, normalized, verified, matched, corrected. Most are recorded
  against the System principal (spec-04 §3). Every principal can read them.

  `recorded_by` is the principal who acted (spec-06 §6.4).

  The table has no principal-scoping column (criterion 42).

  **The subject is a res or an acquisition, exactly one.** `acquired` names an
  acquisition, since no res exists yet; events after placement name a res. The
  `one_subject` check enforces this.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Events.Registry

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "platform_events" do
    field :type, :string
    field :res_id, UUIDv7
    field :acquisition_id, UUIDv7
    field :recorded_by, UUIDv7
    field :occurred_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc """
  Builds a changeset for a platform event. A type the registry does not name in the
  platform class is rejected.
  """
  def changeset(event, attrs) do
    event
    |> cast(attrs, [:id, :type, :res_id, :acquisition_id, :recorded_by, :occurred_at])
    |> validate_required([:type, :recorded_by, :occurred_at])
    |> validate_inclusion(:type, Registry.types(:platform),
      message: "is not a platform event type the registry names"
    )
    |> check_constraint(:res_id, name: :one_subject)
    |> foreign_key_constraint(:res_id)
    |> foreign_key_constraint(:acquisition_id)
    |> foreign_key_constraint(:recorded_by)
  end
end
