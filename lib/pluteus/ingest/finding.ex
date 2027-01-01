defmodule Pluteus.Ingest.Finding do
  @moduledoc "A problem an ingest stage hit, or an outcome it could not decide, recorded for a person to see."

  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias Pluteus.Ingest.FindingWords

  @stages ~w(acquire examine identify place play normalize analyse purge credit corpus match)a

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "ingest_findings" do
    field :stage, Ecto.Enum, values: @stages
    field :kind, :string
    field :permanent, :boolean
    field :detail, :map, default: %{}

    field :acquisition_id, UUIDv7
    field :location, :string
    field :digital_item_id, UUIDv7
    field :input_id, UUIDv7
    field :tool_version_id, UUIDv7
    field :musicbrainz_id, Ecto.UUID
    field :corpus, :string

    field :recorded_at, :utc_datetime_usec
    field :cleared_at, :utc_datetime_usec
    field :cleared_by, UUIDv7
    field :set_aside_at, :utc_datetime_usec
    field :set_aside_by, UUIDv7
    field :reopened_at, :utc_datetime_usec
    field :reopened_by, UUIDv7

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @typedoc "Whether a finding is outstanding, accepted as it is, or asked to be tried again."
  @type state :: :open | :set_aside | :cleared

  @doc "The findings of a query that are in a state."
  @spec in_state(Ecto.Queryable.t(), state()) :: Ecto.Query.t()
  def in_state(findings, :open),
    do: from(f in findings, where: is_nil(f.cleared_at) and is_nil(f.set_aside_at))

  def in_state(findings, :set_aside),
    do: from(f in findings, where: is_nil(f.cleared_at) and not is_nil(f.set_aside_at))

  def in_state(findings, :cleared), do: from(f in findings, where: not is_nil(f.cleared_at))

  def changeset(finding, attrs) do
    finding
    |> cast(attrs, [
      :stage,
      :kind,
      :permanent,
      :detail,
      :acquisition_id,
      :location,
      :digital_item_id,
      :input_id,
      :tool_version_id,
      :musicbrainz_id,
      :corpus,
      :recorded_at
    ])
    |> validate_required([:stage, :kind, :permanent, :recorded_at])
    |> validate_inclusion(:kind, FindingWords.kinds(),
      message: "is a kind of finding the findings registry does not say"
    )
    |> check_constraint(:stage, name: :a_finding_has_a_subject)
    |> check_constraint(:tool_version_id, name: :an_analysis_finding_names_its_tool)
    |> unique_constraint(:location, name: :ingest_findings_one_open_per_location_index)
    |> unique_constraint(:musicbrainz_id,
      name: :ingest_findings_one_open_per_musicbrainz_id_index
    )
    |> unique_constraint(:corpus, name: :ingest_findings_one_open_per_corpus_index)
  end

  def clear_changeset(finding, principal_id, now) do
    finding
    |> change(cleared_at: now, cleared_by: principal_id)
    |> check_constraint(:cleared_at, name: :clearing_is_attributed)
  end
end
