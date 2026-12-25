defmodule Pluteus.Annotations.Annotation do
  @moduledoc "A body attached to a target, with the provenance of whoever or whatever produced it."

  use Ecto.Schema

  import Ecto.Changeset

  alias Pluteus.Catalog.Res
  alias Pluteus.Representation.Registry

  @absence "absence"

  @assertions ~w(sought_not_found known_unknowable known_absent)

  @primary_key {:id, UUIDv7, autogenerate: false}
  @foreign_key_type UUIDv7
  schema "annotations" do
    field :target_id, UUIDv7
    field :body_type, :string
    field :body, :map
    field :principal_id, UUIDv7
    field :derivation_id, UUIDv7
    field :agent_id, UUIDv7
    field :agent_kind, Ecto.Enum, values: Res.kinds()

    timestamps(type: :utc_datetime_usec)
  end

  @type t :: %__MODULE__{}

  @spec authored?(t()) :: boolean()
  def authored?(%__MODULE__{principal_id: principal_id}), do: not is_nil(principal_id)

  @doc "The body type whose subject is a named field of its target."
  @spec absence() :: String.t()
  def absence, do: @absence

  @doc "The three states an absence assertion may make."
  @spec assertions() :: [String.t()]
  def assertions, do: @assertions

  @doc "The state an absence assertion's stored name stands for."
  @spec assertion!(String.t()) :: atom()
  for assertion <- @assertions do
    def assertion!(unquote(assertion)), do: unquote(String.to_atom(assertion))
  end

  def changeset(annotation, attrs) do
    annotation
    |> cast(attrs, [
      :id,
      :target_id,
      :body_type,
      :body,
      :principal_id,
      :derivation_id,
      :agent_id,
      :agent_kind
    ])
    |> validate_required([:id, :target_id, :body_type, :body])
    |> validate_provenance()
    |> validate_absence()
    |> check_constraint(:body, name: :an_absence_assertion_is_authored)
    |> check_constraint(:body, name: :an_absence_assertion_names_a_field)
    |> check_constraint(:derivation_id, name: :provenance_is_a_principal_or_a_derivation)
    |> check_constraint(:agent_id, name: :agent_acts_through_a_principal)
    |> check_constraint(:agent_id, name: :agent_link_is_whole)
    |> check_constraint(:agent_kind, name: :agent_is_an_agent)
    |> check_constraint(:target_id, name: :authored_annotation_targets_the_resource)
    |> foreign_key_constraint(:id)
    |> foreign_key_constraint(:target_id)
    |> foreign_key_constraint(:principal_id)
    |> foreign_key_constraint(:derivation_id)
    |> foreign_key_constraint(:agent_id, name: :annotations_agent_id_fkey)
  end

  defp validate_absence(changeset) do
    case get_field(changeset, :body_type) do
      @absence -> validate_change(changeset, :body, &absence_body/2)
      _other -> changeset
    end
  end

  defp absence_body(:body, %{"field" => field, "assertion" => assertion}) do
    cond do
      not Registry.named?(field) ->
        [body: "#{field} is not a field an absence assertion may be about"]

      assertion not in @assertions ->
        [body: "an absence asserts one of #{Enum.join(@assertions, ", ")}, not #{assertion}"]

      true ->
        []
    end
  end

  defp absence_body(:body, _without_subject),
    do: [body: "an absence assertion carries the field it is about and what it asserts"]

  defp validate_provenance(changeset) do
    case {get_field(changeset, :principal_id), get_field(changeset, :derivation_id)} do
      {nil, nil} ->
        add_error(
          changeset,
          :principal_id,
          "an annotation is authored or derived; this is neither"
        )

      {principal_id, derivation_id} when not is_nil(principal_id) and not is_nil(derivation_id) ->
        add_error(changeset, :derivation_id, "an annotation is authored or derived, not both")

      _one ->
        changeset
    end
  end
end
