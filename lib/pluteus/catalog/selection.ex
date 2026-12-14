defmodule Pluteus.Catalog.Selection do
  @moduledoc """
  Which of a work's expressions a principal is given (spec-01 §8.6, [spec-10] §8.1).

  §8.1 requires the primary action resolve to a specific expression without asking.
  The answer is taken in this order: what the principal chose, then distance from the
  representative expression, then the principal's preference among the nearest. Where
  that too is silent, the surface asks once.

  **What the principal chose.** The ask-once answer recorded for the work, where the
  expression it names still realizes the work.

  **What the work is.** `Pluteus.Catalog.Distance`'s ordering, nearest the canonical
  form first (§8.6). One expression nearest of all answers.

  **What the principal prefers**, among the expressions equally nearest: the
  `audio_language` range, matched against each expression's resolved name by [RFC4647]
  basic filtering (§6.1). The language of an expression is held in its nomen.

  **Nothing tells them apart.** The first of the nearest by identifier is given, and
  the answer is `:tied` with the expressions that tie.

  A work with no expression raises.
  """

  import Ecto.Changeset, only: [add_error: 3]
  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Distance
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.ExpressionChoice
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Representative
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.Work
  alias Pluteus.Preferences
  alias Pluteus.Preferences.Registry
  alias Pluteus.Repo

  @typedoc """
  What a principal is given for a work.

  `by` says what answered (§8.6:794). `tied` names the expressions that tie where `by`
  is `:tied`, and is empty otherwise.

  `digital_item` is the file the action would act on, and is nil for a work with no
  file (spec-01 §5.2).
  """
  @type t :: %{
          expression: Expression.t(),
          digital_item: Ecto.UUID.t() | nil,
          alternatives: non_neg_integer(),
          by: :only | :chosen | :nearest | :preferred | :tied,
          tied: [Ecto.UUID.t()]
        }

  @doc """
  The expression and digital item a principal is given for a work, and how many other
  expressions there were.

  Alternatives are the other expressions, counted as §8.1 requires.
  """
  @spec for_principal(Ecto.UUID.t(), Ecto.UUID.t(), Profile.t()) :: t()
  def for_principal(work_id, principal_id, %Profile{} = profile) do
    case Repo.all(from e in Expression, where: e.work_id == ^work_id) do
      [] ->
        raise ArgumentError, "work #{work_id} has no expression to select among"

      [only] ->
        answer({only, :only, []}, 0)

      expressions ->
        work_id
        |> decide(principal_id, profile, expressions)
        |> answer(length(expressions) - 1)
    end
  end

  defp answer({expression, by, tied}, alternatives) do
    %{
      expression: expression,
      digital_item: carrier(expression.id),
      alternatives: alternatives,
      by: by,
      tied: tied
    }
  end

  # The file the action would act on, first by identifier.
  defp carrier(expression_id) do
    Repo.one(
      from d in DigitalItem,
        join: b in Embodiment,
        on: b.manifestation_id == d.manifestation_id,
        where: b.expression_id == ^expression_id,
        order_by: d.id,
        limit: 1,
        select: d.id
    )
  end

  @doc """
  Records the principal's choice for the work, replacing any earlier one.

  Refused where the expression does not realize the work.
  """
  @spec choose(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t()) ::
          {:ok, ExpressionChoice.t()} | {:error, Ecto.Changeset.t()}
  def choose(principal_id, work_id, expression_id) do
    %ExpressionChoice{}
    |> ExpressionChoice.changeset(%{
      principal_id: principal_id,
      work_id: work_id,
      expression_id: expression_id
    })
    |> realizes(work_id, expression_id)
    |> Repo.insert(
      on_conflict: {:replace, [:expression_id, :updated_at]},
      conflict_target: [:principal_id, :work_id]
    )
  end

  @doc """
  What this principal chose for this work, or nil.
  """
  @spec chosen(Ecto.UUID.t(), Ecto.UUID.t()) :: Ecto.UUID.t() | nil
  def chosen(principal_id, work_id) do
    Repo.one(
      from c in ExpressionChoice,
        where: c.principal_id == ^principal_id and c.work_id == ^work_id,
        select: c.expression_id
    )
  end

  defp realizes(changeset, work_id, expression_id) do
    query = from e in Expression, where: e.id == ^expression_id and e.work_id == ^work_id

    if Repo.exists?(query),
      do: changeset,
      else: add_error(changeset, :expression_id, "does not realize that work")
  end

  defp decide(work_id, principal_id, profile, expressions) do
    case Enum.find(expressions, &(&1.id == chosen(principal_id, work_id))) do
      nil -> unchosen(work_id, principal_id, profile, expressions)
      standing -> {standing, :chosen, []}
    end
  end

  defp unchosen(work_id, principal_id, profile, expressions) do
    case nearest(work_id, expressions) do
      [nearest] ->
        {nearest, :nearest, []}

      [first | _] = tied ->
        case preferred(principal_id, profile, tied) do
          nil -> {first, :tied, Enum.map(tied, & &1.id)}
          wanted -> {wanted, :preferred, []}
        end
    end
  end

  # The reserved audio_language value narrows nothing.
  defp preferred(principal_id, profile, expressions) do
    range = Preferences.held(principal_id, "audio_language")

    if range == Registry.reserved("audio_language"),
      do: nil,
      else: matching(range, profile, expressions)
  end

  defp matching(range, profile, expressions) do
    names = Resolution.resolve_many(Enum.map(expressions, & &1.id), profile)

    Enum.find(expressions, fn expression ->
      Resolution.matches?(names[expression.id] && names[expression.id].language, range)
    end)
  end

  # Every expression at the least distance from the work, in identifier order.
  defp nearest(work_id, expressions) do
    work = Repo.get!(Work, work_id)
    significant = Representative.significant(work_id)
    [closest | _] = ordered = Distance.order(expressions, work, significant)
    least = Distance.of(work, closest, significant)

    Enum.take_while(ordered, &(Distance.of(work, &1, significant) == least))
  end
end
