defmodule Pluteus.Listening.Facts do
  @moduledoc """
  What a reading's own surface says about it beyond its chapters ([spec-10] §8.4, §12.1):
  who wrote and who read it, when it was issued, what is known of its bytes, what they are
  held as and in, and where the requesting principal stopped.

  Gathered for the page rather than per band, so the surface costs a fixed number of
  queries whatever the reading's length or the number of files it is held in.
  """

  import Ecto.Query, only: [from: 2, subquery: 1]

  alias Pluteus.Annotations
  alias Pluteus.Assets
  alias Pluteus.Browse.Entries
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.Association
  alias Pluteus.Catalog.Credit
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Expression
  alias Pluteus.Catalog.Nomen
  alias Pluteus.Catalog.Profile
  alias Pluteus.Catalog.Refinements
  alias Pluteus.Catalog.Res
  alias Pluteus.Catalog.Resolution
  alias Pluteus.Events
  alias Pluteus.Ingest.Registry, as: IngestRegistry
  alias Pluteus.Lifecycle.RecycledRes
  alias Pluteus.Lifecycle.Tombstone
  alias Pluteus.Principals.Device
  alias Pluteus.Repo
  alias Pluteus.Surfaces.Registry, as: Surfaces

  @typedoc "One agent a credit names, with what an address to its page needs."
  @type agent :: %{id: Ecto.UUID.t(), kind: atom(), name: String.t()}

  @typedoc """
  Where the principal stopped: the position, whether it was this device or another one
  named by its label, and when it was reported.
  """
  @type stopped :: %{position_ms: non_neg_integer(), on: :this | String.t(), at: DateTime.t()}

  @doc """
  Everything the reading's surface says of `work_id`, carried by `borne`, for one
  principal on one device.
  """
  @spec of(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t() | nil, Profile.t()) :: %{
          credits: [%{role: atom(), agents: [agent()]}],
          issuers: [%{id: Ecto.UUID.t(), name: String.t()}],
          issued: String.t() | nil,
          standing: map() | nil,
          stopped: stopped() | nil,
          held_as: [String.t()],
          held_in: %{files: non_neg_integer(), format: String.t() | nil}
        }
  def of(work_id, borne, principal_id, device_id, %Profile{} = profile) do
    acquired = acquired(borne)

    %{
      credits: credits(work_id, profile),
      issuers: issuers(borne, profile),
      issued: issued(work_id),
      standing: acquired |> Enum.map(& &1.id) |> Assets.standing(),
      stopped: stopped(principal_id, borne, device_id),
      held_as: held_as(acquired),
      held_in: held_in(acquired)
    }
  end

  @doc """
  Whether the reading's author and its reader are the same people, which is said once as
  "Written and read by" rather than as two lines naming everyone twice.
  """
  @spec read_by_its_authors?([%{role: atom(), agents: [agent()]}]) :: boolean()
  def read_by_its_authors?(credits) do
    by_role = Map.new(credits, &{&1.role, MapSet.new(&1.agents, fn agent -> agent.id end)})

    case by_role do
      %{author: authors, narrator: narrators} -> MapSet.equal?(authors, narrators)
      _other -> false
    end
  end

  # spec-04 §6.9 credits the author on the text and the narrator on the reading of it, so
  # both levels are read. Each role keeps its people in the order they are credited in, and
  # a role a member corrected is read as the member said it.
  defp credits(work_id, profile) do
    in_force =
      Repo.all(
        from c in Credit.in_force(),
          left_join: x in Expression,
          on: x.id == c.expression_id,
          where: c.work_id == ^work_id or x.work_id == ^work_id,
          where: not is_nil(c.agent_id),
          order_by: [asc: c.role, asc: c.position, asc: c.id]
      )

    ids = in_force |> Enum.map(& &1.agent_id) |> Enum.uniq()
    kinds = Map.new(Repo.all(from r in Res, where: r.id in ^ids, select: {r.id, r.kind}))
    credits = for credit <- in_force, do: {credit.role, credit.agent_id, kinds[credit.agent_id]}

    names = Resolution.resolve_many(ids, profile)

    for role <- credits |> Enum.map(&elem(&1, 0)) |> Enum.uniq() do
      agents =
        for {^role, id, kind} <- credits, uniq: true do
          %{id: id, kind: kind, name: Map.fetch!(names, id).nomen_string}
        end

      %{role: role, agents: agents}
    end
  end

  # Who published the reading (LRM-R7), by the names they are known by: placement records
  # the publisher its files' tags name on the reading's manifestation, and a publisher a
  # member named outranks it.
  defp issuers(borne, profile) do
    agents = in_force(borne, Refinements.name!("issued-by"))
    names = Resolution.resolve_many(agents, profile)

    for agent <- agents, names[agent], do: %{id: agent, name: names[agent].nomen_string}
  end

  @doc """
  The res a manifestation is associated with under a refinement, by the most
  authoritative layer that associates it with any: where a member said, what the member
  said, and otherwise what placement read. In the order they were recorded.
  """
  @spec in_force(Ecto.UUID.t(), String.t()) :: [Ecto.UUID.t()]
  def in_force(subject_id, refinement) do
    held =
      Repo.all(
        from a in Association,
          where: a.subject_id == ^subject_id and a.refinement == ^refinement,
          order_by: [asc: a.inserted_at, asc: a.object_id],
          select: {a.object_id, a.provenance}
      )

    ranks = Nomen.provenance_rank()

    case Enum.min_by(held, &Enum.find_index(ranks, fn p -> p == elem(&1, 1) end), fn -> nil end) do
      nil -> []
      {_object, best} -> for {object, ^best} <- held, do: object
    end
  end

  # The earliest date any of its containers stated, as its year where it has one and as
  # stated where it does not: a date known only to a decade has no year to be said as.
  defp issued(work_id) do
    stated =
      Repo.one(
        from d in subquery(Entries.dates()), where: d.res_id == ^work_id, select: min(d.value)
      )

    case stated do
      nil ->
        nil

      <<year::binary-size(4), _rest::binary>> = date ->
        if year =~ ~r/\A\d{4}\z/, do: year, else: date

      date ->
        date
    end
  end

  # §13.3's winning position for this principal, wherever it was reported from. The
  # device is said as this one or by the label it was enrolled under, which is a display
  # string and never an identifier.
  defp stopped(principal_id, borne, device_id) do
    case Events.resume_position(principal_id, borne) do
      nil ->
        nil

      position ->
        %{
          position_ms: position.position,
          on: on(position.device_id, device_id),
          at: position.reported_at
        }
    end
  end

  defp on(same, same), do: :this
  defp on(device_id, _another), do: Repo.get!(Device, device_id).label

  # The bytes as they arrived, in the order they are read in: what §16.2's standing is
  # about and what the probe read. A recycled or purged copy holds nothing any more.
  defp acquired(borne) do
    Repo.all(
      from a in Asset,
        join: d in DigitalItem,
        on: d.id == a.digital_item_id,
        join: r in AssetRole,
        on: r.asset_id == a.id and r.role_class == :acquired,
        where: d.manifestation_id == ^borne,
        where: a.id not in subquery(from x in RecycledRes, select: x.res_id),
        where: a.id not in subquery(from t in Tombstone, select: t.res_id),
        order_by: [asc_nulls_first: a.part_sequence, asc: a.id],
        select: %{id: a.id, format: a.format}
    )
  end

  # Each distinct way the files are encoded, in a person's words: the codec, the bit rate
  # where the probe read one, the sampling rate and the channels. A reading held in ten
  # files encoded alike is held as one thing, and since a bit rate differs from file to
  # file its files are said as the range they span.
  defp held_as([]), do: []

  defp held_as(acquired) do
    probes = acquired |> Enum.map(& &1.id) |> Annotations.current_bodies("probe")

    acquired
    |> Enum.map(&probes[&1.id])
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&encoded/1)
    |> Enum.group_by(fn {codec, _rate, sampled} -> {codec, sampled} end, &elem(&1, 1))
    |> Enum.sort()
    |> Enum.map(fn {{codec, sampled}, rates} ->
      [Enum.join(Enum.reject([codec, kbps(rates)], &is_nil/1), " "), sampled]
      |> Enum.reject(&(&1 == ""))
      |> Enum.join(", ")
    end)
  end

  defp kbps(rates) do
    case Enum.reject(rates, &is_nil/1) do
      [] -> nil
      rates -> range(Enum.min(rates), Enum.max(rates))
    end
  end

  defp range(same, same), do: "#{same} kbps"
  defp range(low, high), do: "#{low}–#{high} kbps"

  # Bytes that were read and carry no audio are no reading, and raise rather than being
  # described as nothing.
  defp encoded(probe) do
    stream =
      Enum.find(Map.get(probe, "streams", []), &(&1["codec_type"] == "audio")) ||
        raise ArgumentError, "a reading's bytes were read and carry no audio stream"

    sampled =
      [
        stream["sample_rate"] && "#{kilohertz(stream["sample_rate"])} kHz",
        stream["channel_layout"]
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

    {Surfaces.audio_codec_name(stream["codec_name"]),
     kilobits(get_in(probe, ["format", "bit_rate"])), sampled}
  end

  defp kilobits(nil), do: nil

  defp kilobits(stated) do
    case Integer.parse(stated) do
      {bits, _rest} -> div(bits, 1000)
      :error -> nil
    end
  end

  defp kilohertz(rate) do
    hertz = String.to_integer(rate)

    if rem(hertz, 1000) == 0,
      do: Integer.to_string(div(hertz, 1000)),
      else: :erlang.float_to_binary(hertz / 1000, decimals: 2) |> String.trim_trailing("0")
  end

  # How many files the reading is held in, and the household's word for their format where
  # every one of them is the same.
  defp held_in(acquired) do
    formats = acquired |> Enum.map(&IngestRegistry.format_name(&1.format)) |> Enum.uniq()

    %{files: length(acquired), format: if(match?([_one], formats), do: hd(formats))}
  end
end
