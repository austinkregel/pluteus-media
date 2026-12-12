defmodule Pluteus.Reading do
  @moduledoc """
  A publication's text as a surface reads it ([spec-10] §12.1, §11.5).

  §11.5's extracted text is one string, and a reader shows a part of it at a time. What
  divides it is the form feed the extractor wrote. `pdftotext` writes one at each page
  break and a publication's reader one between its documents, so those divisions are the
  publication's own. A plain text has none of its own, and is divided where its
  paragraphs end into pages of the registry's length (§11.5).

  The index over the whole publication is computed from those divisions. §11.5's
  position list exists for a client with no text, and a surface holding the text can
  count it: two artefacts answering the same question can disagree, and this one is
  arithmetic over what is being displayed.

  **An absence is a state and not an error** (§11.6). A reading whose text nobody has
  made yet, one whose bytes a tool could not read, and one with no bytes at all are
  three different facts, and §5.2 is the vocabulary they are reported in.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations
  alias Pluteus.Annotations.Annotation
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Asset, as: Bytes
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Embodiment
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Catalog.WorkCreator
  alias Pluteus.Ingest.Registry, as: Formats
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Presentation
  alias Pluteus.Presentation.Text
  alias Pluteus.Repo
  alias Pluteus.Storage

  @profile "text-extracted"

  @typedoc """
  The text, divided as the publication divides it, with the offset each division begins
  at and the length of the whole. Offsets and length are in characters, which is the
  unit §11.5 indexes a publication in. Its lines are set where the reader that read it
  kept the file's own line breaks, and flow where they end at the publication's elements.
  """
  @type reading :: %{
          divisions: [String.t()],
          offsets: [non_neg_integer()],
          characters: non_neg_integer(),
          lines: :set | :flowing
        }

  @doc """
  The profile a reading's text is held under.
  """
  @spec profile() :: String.t()
  def profile, do: @profile

  @doc """
  Every copy of a work there is text to read, each named by the format it is held in.

  A copy is a manifestation that embodies the work and holds bytes: spec-03 §8.3 keeps
  an `.epub` and a `.txt` of one book as two copies of it rather than merging them, so
  which one is being read is a thing a person chooses and sees. A recycled or purged
  copy is not one, which is the rule every other surface answers for.

  Named by its format, because that is what distinguishes two copies of one text to
  whoever is choosing: both carry the same words and one of them is the one their
  reader renders.
  """
  @spec copies(Ecto.UUID.t()) :: [%{id: Ecto.UUID.t(), format: String.t()}]
  def copies(work_id) do
    Repo.all(
      from x in Expression,
        join: e in Embodiment,
        on: e.expression_id == x.id,
        join: i in DigitalItem,
        on: i.manifestation_id == e.manifestation_id,
        join: a in Bytes,
        on: a.digital_item_id == i.id,
        where: x.work_id == ^work_id,
        where: e.manifestation_id not in subquery(from b in RecycledRes, select: b.res_id),
        where: e.manifestation_id not in subquery(from t in Tombstone, select: t.res_id),
        group_by: e.manifestation_id,
        order_by: e.manifestation_id,
        select: {e.manifestation_id, min(a.format)}
    )
    |> Enum.map(fn {id, format} -> %{id: id, format: Formats.format_name(format)} end)
  end

  @doc """
  Who a publication credits, in the order the catalog holds them.
  """
  @spec credited(Ecto.UUID.t(), Profile.t()) :: [String.t()]
  def credited(work_id, %Profile{} = profile) do
    agents =
      Repo.all(
        from c in WorkCreator,
          where: c.work_id == ^work_id,
          order_by: c.agent_id,
          select: c.agent_id
      )

    names = Resolution.resolve_many(agents, profile)

    for agent <- agents, nomen = names[agent], do: nomen.nomen_string
  end

  @doc """
  When the copy being read was issued, as its own container stated it or as a member
  corrected it.

  Read from the copy rather than from the work, because a date is a property of an
  edition: a reissue and a first printing are one work and two dates, and the one to
  state beside a reading is the one being read.
  """
  @spec stated(Ecto.UUID.t()) :: String.t() | nil
  def stated(manifestation_id) do
    refinement = Refinements.name!("time-of-publication-or-manufacture")

    Repo.one(
      from a in Association.in_force(),
        join: n in Nomen,
        on: n.res_id == a.object_id and is_nil(n.assigner_id),
        where: a.subject_id == ^manifestation_id and a.refinement == ^refinement,
        order_by: n.id,
        limit: 1,
        select: n.nomen_string
    )
  end

  @doc """
  The year a stated date falls in. A date is stated as written, year first, so one stated
  to the day and one stated to the year are the same year; one stated to neither is said
  as it was stated.
  """
  @spec year(String.t()) :: String.t()
  def year(<<year::binary-size(4), _rest::binary>>), do: year
  def year(stated) when is_binary(stated), do: stated

  @doc """
  One holding's text, or the state of its absence. A text a tool tried to read and could
  not carries the finding that says why, since a person told only that it failed cannot
  tell a file in an encoding nothing reads from a tool that crashed.
  """
  @spec read(Ecto.UUID.t()) ::
          {:read, reading()}
          | {:absent, String.t()}
          | {:absent, String.t(), Pluteus.Ingest.Finding.t()}
  def read(subject_id) do
    case Presentation.state(subject_id, @profile) do
      {:held, held} ->
        reading = divided(Storage.read(held.location))
        {:read, Map.put(reading, :lines, Text.lines(Map.fetch!(held.descriptor, "source")))}

      {:absent, "attempted_failed" = state} ->
        {:absent, state, Presentation.failure(subject_id, [@profile], 0)}

      {:absent, state} ->
        {:absent, state}
    end
  end

  @doc """
  Asks for the text to be read out of a holding's bytes.

  Queued rather than done here: reading a four-hundred-page document takes longer than
  a surface may wait, and the job's uniqueness is what keeps two people opening the same
  holding from extracting it twice. A holding with nothing to read from queues nothing,
  which is the 204 the wire answers in the same situation.
  """
  @spec ask(Ecto.UUID.t()) :: :queued | :nothing_to_generate
  def ask(subject_id), do: Presentation.ask(subject_id, @profile)

  @doc """
  Which division a position in characters falls in.
  """
  @spec division_at(reading(), non_neg_integer()) :: non_neg_integer()
  def division_at(%{offsets: offsets}, position) do
    offsets
    |> Enum.take_while(&(&1 <= position))
    |> length()
    |> Kernel.-(1)
    |> max(0)
  end

  @doc """
  How far through the publication a division begins, as a whole number of per cent.

  A publication of no characters is at its beginning, since there is nowhere else in it
  to be.
  """
  @spec share(reading(), non_neg_integer()) :: non_neg_integer()
  def share(%{characters: 0}, _division), do: 0

  def share(%{offsets: offsets, characters: characters}, division) do
    offsets |> Enum.at(division) |> Kernel.*(100) |> div(characters)
  end

  @doc """
  What people have marked in a reading: the passage, who marked it, and when.

  Authored only. spec-02 §10 makes an authored annotation household-visible, which is
  what lets one person's mark be shown to another; a derived one is a tool's reading of
  the text and belongs to whatever asked for it.
  """
  @spec marks(Ecto.UUID.t()) :: [map()]
  def marks(subject_id) do
    quotes =
      for %Address{selector_type: :text_quote} = address <- Catalog.addresses_of(subject_id),
          into: %{},
          do: {address.id, address}

    for %Annotation{} = annotation <- Annotations.authored_on_many(Map.keys(quotes)) do
      address = Map.fetch!(quotes, annotation.target_id)

      %{
        id: annotation.id,
        passage: address.quote_exact,
        before: address.quote_prefix,
        after: address.quote_suffix,
        principal_id: annotation.principal_id,
        marked_at: annotation.inserted_at
      }
    end
  end

  defp divided(text) do
    divisions = String.split(text, "\f")

    {offsets, characters} =
      Enum.map_reduce(divisions, 0, fn division, at ->
        {at, at + String.length(division)}
      end)

    %{divisions: divisions, offsets: offsets, characters: characters}
  end
end
