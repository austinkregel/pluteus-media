defmodule Pluteus.Dedup do
  @moduledoc """
  Finds what may be held twice, and records what a person decides about it
  (spec-03 §8).

  Detection produces candidates. It decides one kind itself: two agents of exactly
  one name (below). Every other pair waits for a person. A pair raised before is
  left as it stands.

  A pair is one row whatever raised it, and a decided pair is never raised again
  ([spec-05] §8.5). The unique index on the pair enforces this.

  Two assets sharing a digest are a candidate only when they realize different
  digital items. The acquired original and its backup copy are byte-identical.

  Two of §8.2's three signals are detected: a shared digest and a shared external
  identifier. Perceptual hashing is not detected: nothing here computes one. A
  member may propose a pair no signal found.

  Two records of agents are a pair too, decided as *same agent* (`Pluteus.Dedup.Agents`).
  A member raises one from an agent's page. Detection pairs an agent a source identifies
  with an agent known only by the name the files gave it where the two carry exactly the
  same name, and decides them one as the System, keeping the identified record
  ([spec-05] §10). A person who knows them to be two says so with "Not right?", and the
  pair, decided, is not joined again.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Actor
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Aggregation
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Manifestation
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Res
  alias Pluteus.Dedup.Agents
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Lifecycle
  alias Pluteus.Lifecycle.Recycling
  alias Pluteus.Principals
  alias Pluteus.Repo

  @doc """
  Records every candidate pair not already recorded, and returns how many were
  new.
  """
  @spec detect(DateTime.t()) :: non_neg_integer()
  def detect(now \\ DateTime.utc_now()) do
    rows =
      for {left_id, right_id, signal} <- found_pairs() do
        %{
          id: UUIDv7.generate(),
          left_id: left_id,
          right_id: right_id,
          signal: signal,
          detected_at: now,
          inserted_at: now,
          updated_at: now
        }
      end

    {count, _} =
      Repo.insert_all(Candidate, rows,
        on_conflict: :nothing,
        conflict_target: [:left_id, :right_id]
      )

    :ok = join_shared_names(now)
    count
  end

  # spec-05 §10: an identified agent and one known only by name, of exactly one name, are
  # decided as one agent, by the System. A decided pair is not open and is left as it
  # stands.
  defp join_shared_names(now) do
    system = Principals.system!().id

    open =
      Repo.all(from c in Candidate, where: c.signal == :shared_name and is_nil(c.decision))

    for pair <- open do
      kept = Agents.keeper(pair.left_id, pair.right_id) || raise "no keeper for #{pair.id}"

      {:ok, _joined} =
        Actor.as(system, fn -> decide(pair.id, :same_agent, system, kept: kept, now: now) end)
    end

    :ok
  end

  # A pair found by more than one query keeps the first signal in this order: digest,
  # external identifier, shared name.
  defp found_pairs do
    Enum.uniq_by(digest_pairs() ++ identifier_pairs() ++ Agents.shared_name_pairs(), fn
      {left_id, right_id, _signal} ->
        {left_id, right_id}
    end)
  end

  @doc """
  Records a pair a member proposes, which no signal found (§8.3).

  The pair is stored in identifier order whichever way round it is given.

  A pair already decided is refused with the decision it carries ([spec-05] §8.5). A
  pair a signal has raised and nobody has decided answers with that row.

  The pair is two holdings or two agents. Two agents that could not be one whichever
  is kept are refused with the reason (`Pluteus.Dedup.Agents.refused_either_way/2`).
  """
  @spec propose(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, Candidate.t()} | {:error, term()}
  def propose(one_id, other_id, principal_id, now \\ DateTime.utc_now()) do
    [left_id, right_id] = Enum.sort([one_id, other_id])

    with :ok <- decidable(left_id, right_id) do
      case raised(left_id, right_id) do
        nil -> record_proposal(left_id, right_id, principal_id, now)
        %Candidate{decision: nil} = open -> {:ok, open}
        %Candidate{decision: decision} -> {:error, {:already_decided, decision}}
      end
    end
  end

  # A pair is two holdings (digital items or manifestations) or two agents. Any other
  # pair is refused.
  defp decidable(left_id, right_id) do
    case {Agents.agent?(left_id), Agents.agent?(right_id)} do
      {true, true} ->
        case Agents.refused_either_way(left_id, right_id) do
          nil -> :ok
          reason -> {:error, reason}
        end

      {false, false} ->
        with :ok <- a_holding(left_id), do: a_holding(right_id)

      {true, false} ->
        {:error, {:not_an_agent, right_id}}

      {false, true} ->
        {:error, {:not_an_agent, left_id}}
    end
  end

  defp a_holding(res_id) do
    case Repo.get!(Res, res_id) do
      %Res{kind: kind} when kind in [:digital_item, :manifestation] -> :ok
      %Res{} -> {:error, {:not_a_holding, res_id}}
    end
  end

  defp raised(left_id, right_id) do
    Repo.one(from c in Candidate, where: c.left_id == ^left_id and c.right_id == ^right_id)
  end

  defp record_proposal(left_id, right_id, principal_id, now) do
    %Candidate{}
    |> Candidate.proposal_changeset(%{
      left_id: left_id,
      right_id: right_id,
      signal: :member,
      detected_at: now,
      raised_by: principal_id
    })
    |> Repo.insert()
  end

  # The levels of a holding, and the one level of an agent. Each moves something and
  # records what it moved.
  @levels ~w(same_holding same_manifestation same_expression same_work)a
  @sameness @levels ++ [:same_agent]

  @typedoc "A level at which a pair is one."
  @type level ::
          :same_holding | :same_manifestation | :same_expression | :same_work | :same_agent

  @typedoc "What a pair may be decided."
  @type decision :: level() | :place_of_capture | :distinct

  @doc """
  Records a person's decision about one pair nobody has decided.

  Every level is carried out with the decision, in one transaction. Each moves
  children under the surviving res and recycles whichever of the res they left is
  holding nothing, attributed to the deciding principal. No asset is purged or deleted
  (§8.3, spec-01 §14.1). What each level moved is recorded on the pair, for
  `redecide/4` to reverse.

  The survivor is the half of the pair named `:kept`, which a decision at a level of
  sameness requires. Matching keeps the half whose identifier was minted first.

  `:same_holding` names two digital items, and a pair with a manifestation for either half
  is refused saying which. The other one's assets are moved under the kept one, and the
  holding they left is recycled, with its manifestation and whatever is above it if they
  are then holding nothing. The bytes do not move.

  `:same_manifestation` is the level above it. The pair names two digital items or
  two manifestations, and the other one's manifestation gives up its digital items
  and its items to the kept one's, which is then recycled along with any expression
  it was the only manifestation of.

  `:same_expression` is the level above that. The pair names two digital items or
  two manifestations, each embodying one expression, and the other one's
  manifestation is moved under the kept one's expression. Whichever of the work and
  expression it was placed under are left holding nothing are recycled, so one work
  remains.

  `:same_work` is the level above it, and is carried out the same way one level
  up: the other one's expressions are realized under the kept one's work, and the
  work they left is recycled if it is holding nothing. **Both expressions
  remain** (spec-04 §6.9). A pair that is also one expression is decided
  `:same_expression`; there is no decision that splits an expression back apart.

  `:same_agent` names two records of agents, and is the one level a pair of agents is
  decided at: every reference to the other record moves to the kept one, and the other
  is recycled (`Pluteus.Dedup.Agents.merge/4`, which says what it refuses).

  `:distinct` carries nothing out. The pair is not raised again (§8.3, [spec-05] §8.5).

  A pair already decided is refused with the decision it carries. `redecide/4` changes it.

  Options:

    * `:kept` — the surviving half of the pair, at a level of sameness.
    * `:now` — the moment of the decision.
  """
  @spec decide(Ecto.UUID.t(), decision(), Ecto.UUID.t(), keyword()) ::
          {:ok, Candidate.t()} | {:error, term()}
  def decide(candidate_id, decision, principal_id, opts \\ []) do
    Repo.transaction(fn ->
      candidate_id |> locked!() |> decided!(decision, principal_id, opts)
    end)
  end

  @doc """
  Changes a decision already made (§8.3, [spec-10] §15.4). What the first decision
  moved is restored: recycled res at their original identifiers, moved children back
  where they were, and credits it carried removed. The pair is then decided anew, in
  one transaction.

  A decision about where a work was made is reconsidered by `reconsider/1`, which
  restores what matching had recorded, and is not changed here.
  """
  @spec redecide(Ecto.UUID.t(), level() | :distinct, Ecto.UUID.t(), keyword()) ::
          {:ok, Candidate.t()} | {:error, term()}
  def redecide(candidate_id, decision, principal_id, opts \\ []) do
    Repo.transaction(fn ->
      candidate_id
      |> locked!()
      |> undone!()
      |> decided!(decision, principal_id, opts)
    end)
  end

  @doc """
  What deciding a pair at a level of sameness would do, without doing it: the res
  that survives at that level, the res that go into the bin, each the root of what
  goes with it, and what moves, with each credit a decision would carry named by the
  expression it goes to, its name and its role.

  The decision is carried out and rolled back. A level the pair does not admit is
  refused with the reason deciding would give. Nothing the rolled-back decision made
  is named by its identifier.

  A pair already decided is planned as `redecide/4` would change it: the first decision
  is put back and the level taken anew.

  `going` is everything the bin would hold, each with its kind. `binned` is only the
  root of each recycling: a recycled work takes its expressions with it.

  The writes are attributed to the principal the plan is for (spec-06 §6.2), inside the
  transaction that is rolled back.
  """
  @spec plan(Ecto.UUID.t(), level(), Ecto.UUID.t(), keyword()) ::
          {:ok, %{String.t() => term()}} | {:error, term()}
  def plan(candidate_id, level, principal_id, opts) when level in @sameness do
    taken = if Repo.get!(Candidate, candidate_id).decision, do: &redecide/4, else: &decide/4

    Repo.transaction(fn ->
      :ok = Actor.set(principal_id)

      case taken.(candidate_id, level, principal_id, opts) do
        {:ok, decided} -> Repo.rollback({:planned, planned(decided)})
        {:error, reason} -> Repo.rollback({:refused, reason})
      end
    end)
    |> case do
      {:error, {:planned, plan}} -> {:ok, plan}
      {:error, {:refused, reason}} -> {:error, reason}
    end
  end

  defp planned(%Candidate{moved: moved}) do
    binned =
      Repo.all(
        from r in Recycling,
          where: r.id in ^moved["recycled"],
          order_by: r.root_id,
          select: r.root_id
      )

    going = Enum.flat_map(moved["recycled"], &Lifecycle.contents/1)

    %{
      "kept" => moved["kept"],
      "binned" => binned,
      "going" =>
        Repo.all(
          from r in Res,
            where: r.id in ^going,
            order_by: r.id,
            select: %{"id" => r.id, "kind" => r.kind}
        ),
      "moved" => moved |> Map.delete("recycled") |> carried_described()
    }
  end

  defp carried_described(%{"carried" => carried} = moved) do
    described =
      Repo.all(
        from c in Credit,
          where: c.id in ^carried,
          order_by: [c.expression_id, c.role, c.position],
          select: %{"expression" => c.expression_id, "name" => c.name, "role" => c.role}
      )

    Map.put(moved, "carried", described)
  end

  defp carried_described(moved), do: moved

  # Two people deciding one pair at once are one after the other: the second meets the
  # first's decision.
  defp locked!(candidate_id),
    do: Repo.one!(from c in Candidate, where: c.id == ^candidate_id, lock: "FOR UPDATE")

  # The decision is written before anything moves. What it moved is written afterwards.
  defp decided!(%Candidate{decision: nil} = candidate, decision, principal_id, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    pending = if decision in @sameness, do: %{}, else: nil

    decided =
      record!(candidate, %{
        decision: decision,
        decided_by: principal_id,
        decided_at: now,
        moved: pending
      })

    case carry_out(decision, candidate, opts, principal_id, now) do
      nil -> decided
      moved -> record!(decided, %{moved: moved})
    end
  end

  defp decided!(%Candidate{decision: decided}, _decision, _principal_id, _opts),
    do: Repo.rollback({:already_decided, decided})

  defp record!(candidate, changes) do
    candidate
    |> Candidate.decision_changeset(changes)
    |> Repo.update()
    |> case do
      {:ok, recorded} -> recorded
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp carry_out(level, candidate, opts, principal_id, now) when level in @sameness do
    with {:ok, kept} <- Keyword.fetch(opts, :kept),
         {:ok, {kept, other}} <- halves(candidate, kept),
         {:ok, moved} <- resolve(level, kept, other, principal_id, now) do
      moved
    else
      :error -> Repo.rollback(:names_no_survivor)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  # A member accepting a place: the association is the household's own ([spec-05] §8.7).
  # Only automatic associations to the captured work are removed.
  defp carry_out(:place_of_capture, candidate, _opts, _principal_id, _now) do
    %{place: place, captured: captured} = place_and_captured!(candidate)
    refinement = Refinements.name!("place-of-capture")

    Repo.delete_all(
      from a in Association,
        where: a.subject_id == ^captured and a.refinement == ^refinement,
        where: a.provenance == :automatic
    )

    case Catalog.associate(captured, place, refinement, :local) do
      {:ok, _association} -> nil
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  # The row records it and there is nothing to move. Each level has its own clause.
  defp carry_out(:distinct, _candidate, _opts, _principal_id, _now), do: nil

  defp halves(%Candidate{left_id: kept, right_id: other}, kept), do: {:ok, {kept, other}}
  defp halves(%Candidate{left_id: other, right_id: kept}, kept), do: {:ok, {kept, other}}
  defp halves(%Candidate{}, kept), do: {:error, {:not_in_pair, kept}}

  # What a decision moved goes back, and the pair is open again for the decision that
  # replaces it.
  defp undone!(%Candidate{decision: nil}), do: Repo.rollback(:not_decided)

  defp undone!(%Candidate{decision: :place_of_capture, id: id}),
    do: raise(ArgumentError, "#{id} decides a place of capture, which is reconsidered")

  defp undone!(%Candidate{decision: :distinct} = candidate), do: reopened!(candidate)

  defp undone!(%Candidate{decision: level, moved: moved} = candidate) when level in @sameness do
    for recycling <- moved["recycled"], do: {:ok, _restored} = Lifecycle.restore(recycling)
    put_back(level, moved)
    reopened!(candidate)
  end

  defp reopened!(candidate), do: candidate |> Candidate.reopened_changeset() |> Repo.update!()

  @doc """
  A member saying a work was not made in a place matching recorded for it ([spec-10]
  §15.1): matching's association is withdrawn, and the pair is recorded as the member's
  decision that the two are distinct, which no later match overturns ([spec-05] §8.7).
  """
  @spec reject_place(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), DateTime.t()) ::
          {:ok, Candidate.t()} | {:error, term()}
  def reject_place(work_id, place_id, principal_id, now \\ DateTime.utc_now()) do
    refinement = Refinements.name!("place-of-capture")
    [left, right] = Enum.sort([work_id, place_id])

    Repo.transaction(fn ->
      {1, _} =
        Repo.delete_all(
          from a in Association,
            where: a.subject_id == ^work_id and a.object_id == ^place_id,
            where: a.refinement == ^refinement and a.provenance == :automatic
        )

      # A pair already raised is the one decided.
      pair =
        Repo.get_by(Candidate, left_id: left, right_id: right) ||
          %Candidate{}
          |> Candidate.proposal_changeset(%{
            left_id: left,
            right_id: right,
            signal: :member,
            detected_at: now,
            raised_by: principal_id
          })
          |> Repo.insert!()

      pair
      |> Candidate.decision_changeset(%{
        decision: :distinct,
        decided_by: principal_id,
        decided_at: now
      })
      |> Repo.update!()
    end)
  end

  @doc """
  Undoes a decision about where a work was made ([spec-10] §15.4), returning what the
  decision replaced.

  An accepted place is withdrawn and the place matching had recorded is restored; a
  proposal declined is open again; a member's rejection of a place matching recorded is
  removed, and that place restored.
  """
  @spec reconsider(Ecto.UUID.t()) :: {:ok, :reopened | :withdrawn} | {:error, term()}
  def reconsider(candidate_id) do
    candidate = Repo.get!(Candidate, candidate_id)
    %{place: place, captured: work} = place_and_captured!(candidate)
    refinement = Refinements.name!("place-of-capture")

    Repo.transaction(fn ->
      case {candidate.signal, candidate.decision} do
        {:matching, :place_of_capture} ->
          {1, _} =
            Repo.delete_all(
              from a in Association,
                where: a.subject_id == ^work and a.object_id == ^place,
                where: a.refinement == ^refinement and a.provenance == :local
            )

          restore_matched(work, candidate.match_record_id, refinement)
          reopen!(candidate)

        {:matching, :distinct} ->
          reopen!(candidate)

        {:member, :distinct} ->
          Repo.delete!(candidate)
          {:ok, _} = Catalog.associate(work, place, refinement, :automatic)
          :withdrawn
      end
    end)
  end

  defp reopen!(candidate) do
    candidate |> Candidate.reopened_changeset() |> Repo.update!()
    :reopened
  end

  # The place the match that raised the proposal recorded, which accepting the proposal
  # withdrew.
  defp restore_matched(work, match_record_id, refinement) do
    case Repo.get!(Pluteus.Matching.MatchRecord, match_record_id).conclusion do
      %{"recorded" => %{"place_id" => recorded}} ->
        {:ok, _} = Catalog.associate(work, recorded, refinement, :automatic)

      %{"recorded" => nil} ->
        :nothing_was_recorded
    end
  end

  # Which half is the place is read from the res kind.
  defp place_and_captured!(%Candidate{left_id: left, right_id: right}) do
    case {Repo.get!(Res, left).kind, Repo.get!(Res, right).kind} do
      {:place, _other} -> %{place: left, captured: right}
      {_other, :place} -> %{place: right, captured: left}
    end
  end

  # Each level returns what it moved: the res kept at the level, what moved under it and
  # from where, and the recyclings holding what the decision emptied.
  defp resolve(:same_holding, kept, other, principal_id, now) do
    with {:ok, kept} <- holding_of(kept, :kept),
         {:ok, losing} <- holding_of(other, :other) do
      held_as_one(kept, losing, principal_id, now)
    end
  end

  # §8.3 moves children under the surviving res. A manifestation's children are its
  # digital items and its items.
  defp resolve(:same_manifestation, kept, other, principal_id, now) do
    kept = manifestation_of!(kept)
    losing = manifestation_of!(other)

    if kept == losing do
      {:error, :already_one_manifestation}
    else
      digital_items = losing |> Catalog.digital_items_of() |> Enum.map(& &1.id)
      items = losing |> Catalog.items_of() |> Enum.map(& &1.id)

      for exemplar <- digital_items ++ items, do: {:ok, _} = Catalog.exemplify(kept, exemplar)

      with {:ok, recycled} <- recycle_emptied_manifestation(losing, [], principal_id, now) do
        {:ok,
         %{
           "kept" => kept,
           "manifestation" => losing,
           "digital_items" => digital_items,
           "items" => items,
           "recycled" => recycled
         }}
      end
    end
  end

  # One expression is the same as one expression: a manifestation embodying several would
  # leave which of them the decision is about to a guess.
  defp resolve(:same_expression, kept, other, principal_id, now) do
    manifestation = manifestation_of!(other)

    with {:ok, kept} <- one_expression(manifestation_of!(kept), :kept),
         {:ok, from} <- one_expression(manifestation, :other) do
      if kept.id == from.id do
        {:error, :already_one_expression}
      else
        move_under(manifestation, from, kept.id, principal_id, now)
      end
    end
  end

  defp resolve(:same_agent, kept, other, principal_id, now),
    do: Agents.merge(kept, other, principal_id, now)

  defp resolve(:same_work, kept, other, principal_id, now) do
    case works_realized_by(manifestation_of!(kept)) do
      [work] ->
        realize_under(
          work,
          Catalog.content_expressions_in(manifestation_of!(other)),
          principal_id,
          now
        )

      [] ->
        {:error, :kept_embodies_no_expression}

      [_ | _] ->
        {:error, :kept_realizes_several_works}
    end
  end

  defp held_as_one(kept, losing, principal_id, now) do
    manifestation_id = Repo.get!(DigitalItem, losing).manifestation_id
    assets = losing |> Catalog.assets_of() |> Enum.map(& &1.id)

    for asset <- assets, do: {:ok, _} = Catalog.hold(kept, asset)

    with {:ok, holding} <- recycle_each([losing], principal_id, now),
         {:ok, above} <-
           recycle_emptied_manifestation(manifestation_id, [losing], principal_id, now) do
      {:ok,
       %{"kept" => kept, "holding" => losing, "assets" => assets, "recycled" => holding ++ above}}
    end
  end

  # Counts the content expressions a manifestation embodies.
  defp one_expression(manifestation_id, half) do
    case {Catalog.content_expressions_in(manifestation_id), half} do
      {[expression], _half} -> {:ok, expression}
      {[], :kept} -> {:error, :kept_embodies_no_expression}
      {[], :other} -> {:error, :other_embodies_no_expression}
      {[_ | _], :kept} -> {:error, :kept_embodies_several_expressions}
      {[_ | _], :other} -> {:error, :other_embodies_several_expressions}
    end
  end

  defp works_realized_by(manifestation_id) do
    manifestation_id
    |> Catalog.content_expressions_in()
    |> Enum.map(& &1.work_id)
    |> Enum.uniq()
  end

  # Every expression the other half embodies is realized under the surviving work. The
  # expressions themselves are not changed (§8.3).
  defp realize_under(work_id, expressions, principal_id, now) do
    moving = expressions |> Enum.reject(&(&1.work_id == work_id)) |> Map.new(&{&1.id, &1.work_id})

    for {expression, _from} <- moving, do: {:ok, _} = Catalog.realize(work_id, expression)

    carried = carry_credits(moving)

    emptied =
      moving
      |> Map.values()
      |> Enum.uniq()
      |> Enum.filter(&(Catalog.expressions_of(&1) == []))

    with {:ok, recycled} <- recycle_each(emptied, principal_id, now) do
      {:ok,
       %{
         "kept" => work_id,
         "expressions" => moving,
         "carried" => carried,
         "recycled" => recycled
       }}
    end
  end

  # Copies the credits of the work each expression leaves onto that expression. The
  # copies are recorded, so putting the decision back removes exactly them.
  defp carry_credits(moving) do
    for {expression, work} <- Enum.sort(moving),
        credit <- Repo.all(from c in Credit, where: c.work_id == ^work, order_by: c.id) do
      %Credit{}
      |> Credit.changeset(%{
        expression_id: expression,
        role: credit.role,
        position: credit.position,
        name: credit.name,
        musicbrainz_id: credit.musicbrainz_id,
        agent_id: credit.agent_id,
        agent_kind: credit.agent_kind,
        provenance: credit.provenance
      })
      |> Repo.insert!()
      |> Map.fetch!(:id)
    end
  end

  # Recycles each res and returns the recycling ids.
  defp recycle_each(res_ids, principal_id, now) do
    Enum.reduce_while(res_ids, {:ok, []}, fn res_id, {:ok, made} ->
      case Lifecycle.recycle(res_id, principal_id, now: now) do
        {:ok, recycling} -> {:cont, {:ok, made ++ [recycling.id]}}
        {:error, reason} -> {:halt, {:error, {res_id, reason}}}
      end
    end)
  end

  # The aggregations selecting an expression are read before it leaves: each one's
  # arrangement, and whether it also selects the kept expression, in which case its
  # selection of the emptied one is dropped rather than moved. Where the expression is
  # still embodied elsewhere, nothing selecting it changes.
  defp move_under(manifestation_id, from, expression_id, principal_id, now) do
    {:ok, _} = Catalog.embody(expression_id, manifestation_id)

    {1, _} =
      Repo.delete_all(
        from e in Embodiment,
          where: e.manifestation_id == ^manifestation_id and e.expression_id == ^from.id
      )

    emptied = if Catalog.manifestations_of(from.id) == [], do: [from], else: []
    aggregated_by = Enum.flat_map(emptied, &selections(&1.id, expression_id))
    carry_aggregations(emptied, expression_id)

    with {:ok, recycled} <- recycle_emptied(emptied, principal_id, now) do
      {:ok,
       %{
         "kept" => expression_id,
         "manifestation" => manifestation_id,
         "from" => from.id,
         "from_work" => from.work_id,
         "aggregated_by" => aggregated_by,
         "recycled" => recycled
       }}
    end
  end

  defp selections(emptied_id, kept_id) do
    selecting_kept =
      Repo.all(
        from a in Aggregation,
          where: a.aggregated_expression_id == ^kept_id,
          select: a.aggregating_expression_id
      )

    Repo.all(
      from a in Aggregation,
        where: a.aggregated_expression_id == ^emptied_id,
        order_by: a.aggregating_expression_id,
        select: {a.aggregating_expression_id, a.arrangement}
    )
    |> Enum.map(fn {aggregating, arrangement} ->
      %{
        "aggregating" => aggregating,
        "arrangement" => arrangement,
        "also_selected_kept" => aggregating in selecting_kept
      }
    end)
  end

  # An expression the decision empties goes into the bin, and every aggregate that selected
  # it selects the one it was decided to be instead: the compilation a track was placed on
  # still holds that track once it is one expression with the album's. An aggregate that
  # already selects the survivor keeps the one selection it has.
  defp carry_aggregations(emptied, kept_id) do
    for %{id: emptied_id} <- emptied do
      already =
        from a in Aggregation,
          where: a.aggregated_expression_id == ^kept_id,
          select: a.aggregating_expression_id

      {_count, _} =
        Repo.delete_all(
          from a in Aggregation,
            where: a.aggregated_expression_id == ^emptied_id,
            where: a.aggregating_expression_id in subquery(already)
        )

      {_count, _} =
        Repo.update_all(
          from(a in Aggregation, where: a.aggregated_expression_id == ^emptied_id),
          set: [aggregated_expression_id: kept_id]
        )
    end

    :ok
  end

  # Returns what each level moved. Recyclings are restored before this runs.
  defp put_back(:same_agent, moved), do: Agents.put_back(moved)

  defp put_back(:same_holding, %{"holding" => holding, "assets" => assets}) do
    for asset <- assets, do: {:ok, _} = Catalog.hold(holding, asset)
  end

  defp put_back(:same_manifestation, %{"manifestation" => manifestation} = moved) do
    for exemplar <- moved["digital_items"] ++ moved["items"],
        do: {:ok, _} = Catalog.exemplify(manifestation, exemplar)
  end

  defp put_back(
         :same_expression,
         %{"manifestation" => manifestation, "kept" => kept, "from" => from} = moved
       ) do
    {:ok, _} = Catalog.embody(from, manifestation)

    {1, _} =
      Repo.delete_all(
        from e in Embodiment,
          where: e.manifestation_id == ^manifestation and e.expression_id == ^kept
      )

    for selection <- moved["aggregated_by"], do: reselect(selection, kept, from)
  end

  # The credits carried to the moved expressions go, and each is again credited only on the
  # work it is back under.
  defp put_back(:same_work, %{"expressions" => expressions, "carried" => carried}) do
    for {expression, work} <- expressions, do: {:ok, _} = Catalog.realize(work, expression)

    {count, _} = Repo.delete_all(from c in Credit, where: c.id in ^carried)

    if count != length(carried) do
      raise "a decision carried #{length(carried)} credits and #{count} were still held"
    end
  end

  # A selection carried to the survivor goes back to the expression it was of; one dropped
  # because its aggregate selected the survivor already is made again beside that one.
  defp reselect(%{"aggregating" => aggregating, "also_selected_kept" => false}, kept, from) do
    {1, _} =
      Repo.update_all(
        from(a in Aggregation,
          where:
            a.aggregating_expression_id == ^aggregating and a.aggregated_expression_id == ^kept
        ),
        set: [aggregated_expression_id: from]
      )
  end

  defp reselect(
         %{"aggregating" => aggregating, "also_selected_kept" => true} = selection,
         _kept,
         from
       ) do
    {:ok, _} =
      %Aggregation{}
      |> Aggregation.changeset(%{
        aggregating_expression_id: aggregating,
        aggregated_expression_id: from,
        arrangement: selection["arrangement"]
      })
      |> Repo.insert()
  end

  # An expression left with no manifestation goes; its work goes with it when
  # it was the work's only expression, and recycling the work takes the
  # expression along.
  defp recycle_emptied(expressions, principal_id, now) do
    work_ids = expressions |> Enum.map(& &1.work_id) |> Enum.uniq()

    expression_counts =
      Map.new(
        Repo.all(
          from e in Expression,
            where: e.work_id in ^work_ids,
            group_by: e.work_id,
            select: {e.work_id, count(e.id)}
        )
      )

    expressions
    |> Enum.map(fn expression ->
      if expression_counts[expression.work_id] == 1, do: expression.work_id, else: expression.id
    end)
    |> Enum.uniq()
    |> recycle_each(principal_id, now)
  end

  defp manifestation_of!(res_id) do
    case Repo.get!(Res, res_id) do
      %Res{kind: :manifestation} -> Repo.get!(Manifestation, res_id).id
      %Res{kind: :digital_item} -> Repo.get!(DigitalItem, res_id).manifestation_id
    end
  end

  # Same holding applies to a digital item. A manifestation half is refused, naming the
  # half.
  defp holding_of(res_id, half) do
    case {Repo.get!(Res, res_id), half} do
      {%Res{kind: :digital_item}, _half} -> {:ok, res_id}
      {%Res{}, :kept} -> {:error, :kept_is_no_holding}
      {%Res{}, :other} -> {:error, :other_is_no_holding}
    end
  end

  # Recycling does not delete rows, so a recycled holding is still returned by
  # `digital_items_of/1`; `going` lists what has already gone. On the same manifestation
  # path `going` is empty.
  defp recycle_emptied_manifestation(manifestation_id, going, principal_id, now) do
    if holds_nothing?(manifestation_id, going) do
      with {:ok, manifestation} <- recycle_each([manifestation_id], principal_id, now),
           {:ok, above} <-
             manifestation_id |> emptied_expressions() |> recycle_emptied(principal_id, now) do
        {:ok, manifestation ++ above}
      end
    else
      {:ok, []}
    end
  end

  defp holds_nothing?(manifestation_id, going) do
    holdings = manifestation_id |> Catalog.digital_items_of() |> Enum.map(& &1.id)

    holdings -- going == [] and Catalog.items_of(manifestation_id) == []
  end

  # Embodiments are kept: the manifestation goes into the bin, and removing its links
  # would restore it detached (spec-01 §14.3).
  defp emptied_expressions(manifestation_id) do
    manifestation_id
    |> Catalog.expressions_in()
    |> Enum.filter(fn expression ->
      expression.id
      |> Catalog.manifestations_of()
      |> Enum.all?(&(&1.id == manifestation_id))
    end)
  end

  @doc """
  Every pair still waiting for a decision.
  """
  @spec open() :: [Candidate.t()]
  def open, do: Repo.all(from c in Candidate, where: is_nil(c.decision))

  @doc """
  Every pair of holdings or of agents nobody has decided, oldest first ([spec-10] §16.1).

  A place proposed for a work is not among them; it is decided where the work is shown
  ([spec-10] §15.4).
  """
  @spec undecided() :: [Candidate.t()]
  def undecided, do: Repo.all(from c in undecided_pairs(), order_by: [c.detected_at, c.id])

  @doc """
  How many pairs nobody has decided.
  """
  @spec undecided_count() :: non_neg_integer()
  def undecided_count, do: Repo.aggregate(undecided_pairs(), :count)

  defp undecided_pairs do
    from c in Candidate,
      where: is_nil(c.decision),
      where: is_nil(c.proposed) or c.proposed != ^:place_of_capture
  end

  @spec involving(Ecto.UUID.t()) :: [Candidate.t()]
  def involving(res_id) do
    Repo.all(from c in Candidate, where: c.left_id == ^res_id or c.right_id == ^res_id)
  end

  defp digest_pairs do
    Repo.all(
      from a in Asset,
        join: b in Asset,
        on: a.digest == b.digest and a.digital_item_id < b.digital_item_id,
        distinct: true,
        select: {a.digital_item_id, b.digital_item_id, :digest}
    )
  end

  # A name in a scheme is an external identifier (spec-01 §4.3).
  #
  # Only pairs a decision can name are raised: two digital items or two manifestations.
  # Two expressions or two works sharing an identifier are equated by matching
  # ([spec-05] §8.4).
  defp identifier_pairs do
    decidable = [:digital_item, :manifestation]

    Repo.all(
      from n in Nomen,
        join: m in Nomen,
        on:
          n.scheme == m.scheme and n.nomen_string == m.nomen_string and
            n.res_id < m.res_id,
        join: a in Res,
        on: a.id == n.res_id,
        join: b in Res,
        on: b.id == m.res_id,
        where: not is_nil(n.scheme),
        where: a.kind in ^decidable and b.kind in ^decidable,
        distinct: true,
        select: {n.res_id, m.res_id, :external_identifier}
    )
  end
end
