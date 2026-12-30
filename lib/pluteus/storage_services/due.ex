defmodule Pluteus.StorageServices.Due do
  @moduledoc "The library files a storage service is to read whole, in the order they are given."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Asset
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.StorageServices.Reading

  @again_after_seconds 86_400

  @doc "Files of the roots named whose digest is due: those asked for, then possible copies, then every other without one."
  @spec digests([String.t()], DateTime.t()) :: Ecto.Query.t()
  def digests(roots, now) do
    from q in placed_in(roots),
      join: a in Asset,
      on: a.id == q.id,
      left_join: r in Reading,
      on: r.asset_id == q.id and r.kind == :digest,
      where: is_nil(r.leased_until) or r.leased_until <= ^now,
      where:
        not is_nil(r.asked_at) or
          (is_nil(a.digest) and (is_nil(r.finished_at) or r.finished_at <= ^given_up_before(now))),
      order_by: [asc_nulls_last: r.asked_at, desc: exists(possible_copies()), asc: q.id]
  end

  @doc "Files of the roots named whose sound is wanted: music and audiobooks, then films, then every other."
  @spec sound([String.t()], DateTime.t()) :: Ecto.Query.t()
  def sound(roots, now) do
    from q in placed_in(roots),
      join: r in Reading,
      on: r.asset_id == q.id and r.kind == :audio,
      where: is_nil(r.arrived_at),
      where: is_nil(r.leased_until) or r.leased_until <= ^now,
      where: is_nil(r.finished_at) or r.finished_at <= ^given_up_before(now),
      order_by: [desc: q.media_class == :audio, desc: q.category == "film", asc: q.id]
  end

  defp placed_in(roots) do
    from q in Acquisition,
      as: :file,
      where: q.root in ^roots and q.state == :placed,
      where: is_nil(q.missing_since) and is_nil(q.inbox_released_at)
  end

  defp given_up_before(now), do: DateTime.add(now, -@again_after_seconds, :second)

  defp possible_copies do
    from other in Acquisition,
      where: other.size == parent_as(:file).size and other.id != parent_as(:file).id,
      where: is_nil(other.sample) or other.sample == parent_as(:file).sample,
      where: is_nil(other.missing_since) and other.state not in [:vanished, :superseded],
      select: 1
  end
end
