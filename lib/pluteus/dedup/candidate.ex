defmodule Pluteus.Dedup.Candidate do
  @moduledoc """
  A pair that one signal suggests may be the same thing, and what a person
  decided about it (spec-03 §8.3).

  The pair is stored in one order, so detecting it again meets this row rather
  than creating another, and a decision made here is never reopened by a later
  run.

  One row per pair, whatever raised it. [spec-05] §8.5 makes a candidate matching
  raised and a candidate a member proposed one kind of thing appearing in one
  place, so `signal` records the signal that *first* raised the pair rather than
  every signal that has seen it. A second signal meeting a pair already raised
  adds nothing, and meeting one already decided must add nothing.

  A candidate matching raised carries what [spec-05] §8.5 requires of one: the decision
  it proposes, the source that suggested it, the match record holding the evidence, and
  the source's own score where it gave one. It is decided as proposed or as distinct.

  A level of sameness is proposed where matching equates two res itself ([spec-05]
  §8.4): the pair is the one the equation was carried out through, decided as proposed by
  the System principal, so that it is a decided pair like any other and a member's later
  decision about the two is recorded on the same row. A member may decide such a pair at
  any level of sameness, or distinct; a proposed association only as proposed or distinct.

  A decision at a level of sameness records what it moved, which is what reverses it, and
  a decision at no level of sameness has nothing to record.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @signals ~w(digest perceptual external_identifier member matching shared_name)a
  @decisions ~w(same_holding same_manifestation same_expression same_work same_agent place_of_capture distinct)a
  @proposals ~w(place_of_capture same_expression same_work)a

  @primary_key {:id, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7
  schema "duplicate_candidates" do
    field :left_id, UUIDv7
    field :right_id, UUIDv7
    field :signal, Ecto.Enum, values: @signals
    field :detected_at, :utc_datetime_usec
    field :raised_by, UUIDv7
    field :decision, Ecto.Enum, values: @decisions
    field :decided_by, UUIDv7
    field :decided_at, :utc_datetime_usec
    field :moved, :map

    field :proposed, Ecto.Enum, values: @proposals
    field :source, :string
    field :match_record_id, UUIDv7
    field :score, :float

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @doc """
  The levels a decision may name, which the column's check constraint also holds.
  """
  @spec decisions() :: [atom()]
  def decisions, do: @decisions

  @doc """
  A pair a member proposes, which no signal found.
  """
  def proposal_changeset(candidate, attrs) do
    candidate
    |> cast(attrs, [:left_id, :right_id, :signal, :detected_at, :raised_by])
    |> validate_required([:left_id, :right_id, :signal, :detected_at, :raised_by])
    |> check_constraint(:left_id, name: :pair_is_ordered)
    |> check_constraint(:raised_by, name: :a_member_candidate_names_its_member)
    |> unique_constraint([:left_id, :right_id],
      name: :duplicate_candidates_left_id_right_id_index
    )
    |> foreign_key_constraint(:left_id)
    |> foreign_key_constraint(:right_id)
    |> foreign_key_constraint(:raised_by)
  end

  @doc """
  A pair matching raised from a resemblance, with what it proposes and the record of
  why ([spec-05] §8.5).
  """
  def raised_changeset(candidate, attrs) do
    candidate
    |> cast(attrs, [
      :left_id,
      :right_id,
      :signal,
      :detected_at,
      :proposed,
      :source,
      :match_record_id,
      :score
    ])
    |> validate_required([
      :left_id,
      :right_id,
      :detected_at,
      :proposed,
      :source,
      :match_record_id
    ])
    |> put_change(:signal, :matching)
    |> check_constraint(:left_id, name: :pair_is_ordered)
    |> check_constraint(:proposed, name: :a_matching_candidate_names_its_evidence)
    |> foreign_key_constraint(:left_id)
    |> foreign_key_constraint(:right_id)
    |> foreign_key_constraint(:match_record_id)
  end

  @doc """
  A decision withdrawn by the person it is theirs to make, which leaves the pair open.
  """
  def reopened_changeset(candidate),
    do: change(candidate, decision: nil, decided_by: nil, decided_at: nil, moved: nil)

  def decision_changeset(candidate, attrs) do
    candidate
    |> cast(attrs, [:decision, :decided_by, :decided_at, :moved])
    |> validate_required([:decision, :decided_by, :decided_at])
    |> check_constraint(:decision, name: :decision_must_be_known)
    |> check_constraint(:decision, name: :decision_is_attributed)
    |> check_constraint(:decision, name: :a_proposal_is_decided_as_proposed)
    |> check_constraint(:moved, name: :a_decision_records_what_it_moved)
    |> foreign_key_constraint(:decided_by)
  end
end
