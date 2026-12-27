defmodule Pluteus.StorageServices.Due do
  @moduledoc "The library files a storage service is to read whole, in the order they are given."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Catalog.Asset
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.StorageServices.Reading

  @again_after_seconds 86_400

  @doc "Files of the roots named: those asked for, then possible copies, then every other without a digest."
  @spec query([String.t()], DateTime.t()) :: Ecto.Query.t()
  def query(roots, now) do
    given_up_before = DateTime.add(now, -@again_after_seconds, :second)

    from q in Acquisition,
      as: :file,
      join: a in Asset,
      on: a.id == q.id,
      left_join: r in Reading,
      on: r.asset_id == q.id,
      where: q.root in ^roots and q.state == :placed,
      where: is_nil(q.missing_since) and is_nil(q.inbox_released_at),
      where: is_nil(r.leased_until) or r.leased_until <= ^now,
      where:
        not is_nil(r.asked_at) or
          (is_nil(a.digest) and (is_nil(r.finished_at) or r.finished_at <= ^given_up_before)),
      order_by: [asc_nulls_last: r.asked_at, desc: exists(possible_copies()), asc: q.id],
      select: %{
        asset_id: q.id,
        root: q.root,
        path: q.inbox_path,
        size: q.size,
        mtime: q.mtime
      }
  end

  defp possible_copies do
    from other in Acquisition,
      where: other.size == parent_as(:file).size and other.id != parent_as(:file).id,
      where: is_nil(other.sample) or other.sample == parent_as(:file).sample,
      where: is_nil(other.missing_since) and other.state not in [:vanished, :superseded],
      select: 1
  end
end
