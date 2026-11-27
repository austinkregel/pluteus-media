defmodule PluteusWeb.Deciding do
  @moduledoc """
  Deciding what a pair of holdings is, wherever the pair is shown (spec-03 §8.3, [spec-10]
  §15.4): the levels, each said in the words of what the two are and described by what
  deciding it would do, the name that survives, and the decision itself.

  One control rather than one per surface, because §15.4 makes a decision correctable
  from wherever it is shown and a person meets the same pair on the findings surface and
  on the page of the song it made. What differs between them is only what else happens
  in the transaction — the findings surface clears the report of an equation it replaces
  — which the caller passes in.

  A pair nobody has decided opens with nothing chosen. A decided pair opens on its own
  decision, which is what a person saying it is not right is disagreeing with, and offers
  "Not the same" beside the levels.

  A pair of agents has one level, so there is nothing to choose between and the panel
  says what that level does rather than offering it. It opens on the first name whose
  record may be kept, since keeping some records is refused (`Pluteus.Dedup.Agents`).
  """

  use PluteusWeb, :html

  import PluteusWeb.Choice, only: [choice: 1]

  alias Pluteus.Actor
  alias Pluteus.Dedup
  alias Pluteus.Dedup.Candidate
  alias Pluteus.Music.SongPage
  alias Pluteus.Repo
  alias PluteusWeb.Pairs
  alias PluteusWeb.Words

  @typedoc "What is chosen in an open panel, and what each level would do with that name kept."
  @type state :: %{kept: Ecto.UUID.t(), level: Dedup.level() | :distinct | nil, levels: [map()]}

  @doc """
  The panel opened on a pair: the half minted first offered as the name kept, which is
  the one matching keeps, and the pair's own decision chosen where it has one.
  """
  @spec open(map(), Ecto.UUID.t()) :: state()
  def open(%{kind: :agents} = card, principal_id) do
    offered =
      for half <- card.halves, do: {half.id, Pairs.levels(card, half.id, principal_id)}

    {kept, levels} =
      Enum.find(offered, List.first(offered), fn {_id, [level]} -> Map.has_key?(level, :said) end)

    %{kept: kept, level: card.candidate.decision || :same_agent, levels: levels}
  end

  def open(card, principal_id) do
    [first, _second] = card.halves

    %{
      kept: first.id,
      level: card.candidate.decision,
      levels: Pairs.levels(card, first.id, principal_id)
    }
  end

  @doc """
  The panel after a person changed what is chosen. Choosing that the two are not the
  same keeps no name, so the names are not asked for then, and the one chosen before
  stands for when another level is chosen again; a different name asks again what each
  level would do, since which half is kept can change what a level admits.
  """
  @spec changed(state(), map(), map(), Ecto.UUID.t()) :: state()
  def changed(state, card, params, principal_id) do
    kept = Map.get(params, "kept", state.kept)
    _halves = Pairs.kept_and_other(card.halves, kept)
    level = params |> Map.get("level") |> level!(card)

    levels =
      if kept == state.kept, do: state.levels, else: Pairs.levels(card, kept, principal_id)

    %{state | kept: kept, level: level, levels: levels}
  end

  @doc """
  The level a panel offered, read back from what the form sent: by the registry's own
  word, against the list, rather than turned into an atom. Not the same is offered only
  for a pair already decided; anything else sent was never offered, and raises.
  """
  @spec level!(String.t() | nil, map()) :: Dedup.level() | :distinct | nil
  def level!(nil, _card), do: nil

  def level!("distinct", %{candidate: %Candidate{decision: decision}})
      when not is_nil(decision),
      do: :distinct

  def level!(level, card) do
    Enum.find(Pairs.levels_of(card), &(Atom.to_string(&1) == level)) ||
      raise ArgumentError, "#{inspect(level)} is not a level this surface offers"
  end

  @doc """
  Decides the pair as the person chose, attributed to them, with whatever else the
  caller does in the same transaction, and answers what to say about it. A pair someone
  decided while the panel was open is answered as that rather than decided again.
  """
  @spec decide(map(), map(), Ecto.UUID.t(), (-> term())) ::
          {:ok, map()} | {:error, :decided_meanwhile}
  def decide(card, params, principal_id, also \\ fn -> :ok end) do
    level = params |> Map.fetch!("level") |> level!(card)

    halves =
      if level == :distinct,
        do: nil,
        else: Pairs.kept_and_other(card.halves, Map.fetch!(params, "kept"))

    Actor.as(principal_id, fn ->
      Repo.transaction(fn -> carried_out(card, level, halves, principal_id, also) end)
    end)
    |> case do
      {:ok, _decided} -> {:ok, notice(card, level, halves)}
      {:error, {:already_decided, _decision}} -> {:error, :decided_meanwhile}
    end
  end

  @doc """
  Decides a pair nobody has decided distinct, which is what "Not the same" on its card
  does without opening anything.
  """
  @spec distinct(map(), Ecto.UUID.t()) :: {:ok, map()} | {:error, :decided_meanwhile}
  def distinct(%{candidate: %Candidate{decision: nil}} = card, principal_id) do
    Actor.as(principal_id, fn -> Dedup.decide(card.id, :distinct, principal_id) end)
    |> case do
      {:ok, _decided} -> {:ok, notice(card, :distinct, nil)}
      {:error, {:already_decided, _decision}} -> {:error, :decided_meanwhile}
    end
  end

  defp carried_out(card, level, halves, principal_id, also) do
    case decision(card.candidate.decision, card.id, level, halves, principal_id) do
      {:ok, decided} ->
        also.()
        decided

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp decision(nil, id, level, {kept, _other}, principal),
    do: Dedup.decide(id, level, principal, kept: kept.id)

  defp decision(_decided, id, :distinct, nil, principal),
    do: Dedup.redecide(id, :distinct, principal)

  defp decision(_decided, id, level, {kept, _other}, principal),
    do: Dedup.redecide(id, level, principal, kept: kept.id)

  # What a decision did, said once it is done, and where to look. A song's page carries
  # "Not right?" for a decision that made two recordings one song, so that is said where
  # it is so.
  defp notice(%{kind: :agents} = card, :distinct, nil) do
    [left, right] = card.halves

    %{
      said:
        "You decided #{Words.isolated(left.name)} and #{Words.isolated(right.name)} are not " <>
          "the same. " <>
          "Nothing will join them again unless someone decides otherwise.",
      at: nil,
      opened: nil
    }
  end

  defp notice(%{kind: :agents} = card, :same_agent, {kept, other}) do
    noun = card.words.noun

    %{
      said:
        "You decided #{Words.isolated(other.name)} is the same #{noun} as " <>
          "#{Words.isolated(kept.name)}.",
      at: kept.at,
      opened: "Open the #{noun}"
    }
  end

  defp notice(card, :distinct, nil) do
    [left, right] = card.halves

    %{
      said:
        "You decided #{left.label} and #{right.label} are not the same. " <>
          "Nothing will join them again unless someone decides otherwise.",
      at: nil,
      opened: nil
    }
  end

  defp notice(card, level, {kept, other}) do
    noun = Pairs.noun(card, level)
    work = card.words.nouns.work

    # The kept half's own work is the one the decision leaves standing.
    survivor = kept.own_work_id

    changed =
      if (level == :same_work and survivor) && SongPage.drawn?(survivor),
        do: " Not right? on the #{work} changes it.",
        else: ""

    %{
      said: "You decided #{other.label} is the same #{noun} as #{kept.label}.#{changed}",
      at: survivor && ~p"/works/#{survivor}",
      opened: "Open the #{work}"
    }
  end

  attr :card, :map, required: true
  attr :deciding, :map, required: true
  attr :principal_name, :string, required: true

  @doc """
  The levels and the name that survives, in one form.
  """
  def panel(%{card: %{kind: :agents}} = assigns) do
    [level] = assigns.deciding.levels

    assigns =
      assigns
      |> assign(:decided?, not is_nil(assigns.card.candidate.decision))
      |> assign(:level, level)
      |> assign(
        :refused?,
        assigns.deciding.level == :same_agent and Map.has_key?(level, :refused)
      )

    ~H"""
    <form
      id={"deciding-#{@card.id}"}
      phx-change="deciding"
      phx-submit="decide"
      class={[
        "grid gap-8 pt-4 lg:grid-cols-[3fr_2fr]",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <input type="hidden" name="pair" value={@card.id} />

      <fieldset
        :if={@decided?}
        class="flex min-w-0 flex-col gap-1"
        aria-labelledby={"what-#{@card.id}"}
      >
        <h3 id={"what-#{@card.id}"} class="mb-1 text-body-md font-medium text-on-surface-strong">
          What are they?
        </h3>

        <.choice
          id={"level-#{@card.id}-same_agent"}
          name="level"
          value={:same_agent}
          checked={@deciding.level == :same_agent}
          disabled={Map.has_key?(@level, :refused)}
          label={@level.label}
          said={if @level[:said], do: Enum.join(@level.said, " "), else: @level.refused <> "."}
        />

        <.choice
          id={"level-#{@card.id}-distinct"}
          name="level"
          value={:distinct}
          checked={@deciding.level == :distinct}
          label="Not the same"
          said="The two are separated again, exactly as they were before they were joined, and nothing joins them again unless someone decides otherwise."
        />

        <p :if={@refused?} id={"refused-#{@card.id}"} class="text-body-sm text-on-surface-muted">
          {@level.refused}.
        </p>
      </fieldset>

      <div :if={!@decided?} class="flex min-w-0 flex-col gap-2">
        <input type="hidden" name="level" value="same_agent" />
        <h3 id={"what-#{@card.id}"} class="text-body-md font-medium text-on-surface-strong">
          {@level.label}
        </h3>
        <ul
          :if={@level[:said]}
          id={"moves-#{@card.id}"}
          aria-labelledby={"what-#{@card.id}"}
          class="flex list-disc flex-col gap-1 ps-5 text-body-sm text-on-surface-muted"
        >
          <li :for={sentence <- @level.said}>{sentence}</li>
        </ul>
        <p
          :if={@level[:refused]}
          id={"refused-#{@card.id}"}
          class="text-body-sm text-on-surface-muted"
        >
          {@level.refused}.
        </p>
      </div>

      <div class="flex flex-col gap-4">
        <fieldset
          :if={@deciding.level != :distinct}
          class="flex min-w-0 flex-col gap-1"
          aria-labelledby={"name-#{@card.id}"}
        >
          <h3 id={"name-#{@card.id}"} class="mb-1 text-body-md font-medium text-on-surface-strong">
            The {@card.words.noun} is called
          </h3>

          <.choice
            :for={half <- @card.halves}
            id={"kept-#{@card.id}-#{half.id}"}
            name="kept"
            value={half.id}
            checked={@deciding.kept == half.id}
            label={half.name}
            said={half.named_by}
          />
        </fieldset>

        <div class="flex flex-col gap-2 sm:flex-row">
          <.button
            type="submit"
            id={"decide-#{@card.id}"}
            disabled={@refused? or is_nil(@deciding.level)}
            aria-describedby={
              cond do
                @refused? -> "refused-#{@card.id}"
                is_nil(@deciding.level) -> "decide-why-#{@card.id}"
                true -> nil
              end
            }
            variant="strong"
            class="grow"
          >
            {decide_label(@deciding)}
          </.button>
          <.button
            type="button"
            id={"cancel-#{@card.id}"}
            phx-click="cancel"
            phx-value-id={@card.id}
            variant="bare"
            class="sm:w-28 sm:shrink-0"
          >
            Cancel
          </.button>
        </div>

        <p
          :if={is_nil(@deciding.level)}
          id={"decide-why-#{@card.id}"}
          class="text-body-sm text-on-surface-muted"
        >
          Choose whether they are one first.
        </p>

        <p class="text-body-sm text-on-surface-muted">
          {recorded_against(@principal_name)} Not right? on the {@card.words.noun} changes it while the recycle bin holds what it emptied, for {Pairs.window_days()} days.
        </p>
      </div>
    </form>
    """
  end

  def panel(assigns) do
    assigns = assign(assigns, :decided?, not is_nil(assigns.card.candidate.decision))

    ~H"""
    <form
      id={"deciding-#{@card.id}"}
      phx-change="deciding"
      phx-submit="decide"
      class={[
        "grid gap-8 pt-4 lg:grid-cols-[3fr_2fr]",
        "border-t-[length:var(--sys-border-width-hairline)] border-border-subtle"
      ]}
    >
      <input type="hidden" name="pair" value={@card.id} />

      <fieldset class="flex min-w-0 flex-col gap-1" aria-labelledby={"what-#{@card.id}"}>
        <h3 id={"what-#{@card.id}"} class="mb-1 text-body-md font-medium text-on-surface-strong">
          What are they?
        </h3>

        <.choice
          :for={level <- @deciding.levels}
          id={"level-#{@card.id}-#{level.level}"}
          name="level"
          value={level.level}
          checked={@deciding.level == level.level}
          disabled={Map.has_key?(level, :refused)}
          label={level.label}
          said={level[:said] || level.refused}
        />

        <.choice
          :if={@decided?}
          id={"level-#{@card.id}-distinct"}
          name="level"
          value={:distinct}
          checked={@deciding.level == :distinct}
          label="Not the same"
          said="The two are separated again, exactly as they were before they were joined, and nothing joins them again unless someone decides otherwise."
        />
      </fieldset>

      <div class="flex flex-col gap-4">
        <fieldset
          :if={@deciding.level != :distinct}
          class="flex min-w-0 flex-col gap-1"
          aria-labelledby={"name-#{@card.id}"}
        >
          <h3 id={"name-#{@card.id}"} class="mb-1 text-body-md font-medium text-on-surface-strong">
            The {@card.words.nouns.work} is called
          </h3>

          <.choice
            :for={half <- @card.halves}
            id={"kept-#{@card.id}-#{half.id}"}
            name="kept"
            value={half.id}
            checked={@deciding.kept == half.id}
            label={half.name}
            said={"As #{half.label} names it"}
          />
        </fieldset>

        <div class="flex flex-col gap-2 sm:flex-row">
          <.button
            type="submit"
            id={"decide-#{@card.id}"}
            disabled={is_nil(@deciding.level)}
            aria-describedby={is_nil(@deciding.level) && "decide-why-#{@card.id}"}
            variant="strong"
            class="grow"
          >
            {decide_label(@deciding)}
          </.button>
          <.button
            type="button"
            id={"cancel-#{@card.id}"}
            phx-click="cancel"
            phx-value-id={@card.id}
            variant="bare"
            class="sm:w-28 sm:shrink-0"
          >
            Cancel
          </.button>
        </div>

        <p
          :if={is_nil(@deciding.level)}
          id={"decide-why-#{@card.id}"}
          class="text-body-sm text-on-surface-muted"
        >
          Choose what they are first.
        </p>

        <p class="text-body-sm text-on-surface-muted">
          {recorded_against(@principal_name)} The recycle bin holds what a decision empties for {Pairs.window_days()} days.
        </p>
      </div>
    </form>
    """
  end

  defp decide_label(%{level: nil}), do: "Decide"
  defp decide_label(%{level: :distinct}), do: "Decide: not the same"

  defp decide_label(%{level: level, levels: levels}) do
    %{label: label} = Enum.find(levels, &(&1.level == level))

    "Decide: " <> Words.lowercased(label)
  end

  defp recorded_against(nil), do: "Recorded against a principal with no person of its own."

  defp recorded_against(name) when is_binary(name),
    do: "Recorded against #{Words.isolated(name)}."
end
