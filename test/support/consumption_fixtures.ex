defmodule Pluteus.ConsumptionFixtures do
  @moduledoc "Resume positions as a session reports them, on a categorised work with a device."

  alias Pluteus.Authorization
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Events
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals

  @extent 7_200_000
  @position 900_000

  @doc "A work of a category, with a device of the principal's, plus `:device`."
  @spec resumable_work!(Ecto.UUID.t(), String.t(), String.t()) :: map()
  def resumable_work!(principal_id, name \\ "The Long Goodbye", category \\ "film") do
    {:ok, catalogued} = Catalog.create_work(name)

    {:ok, _} =
      Catalog.categorize(catalogued.work.id, Place.category_scheme(), category, :automatic)

    {:ok, _} = Addressing.record_extent(catalogued.work.id, :millisecond, @extent)

    {:ok, %{device: device}} =
      Principals.bind_device(principal_id, "a test device", Authorization.grantable())

    Map.put(catalogued, :device, device)
  end

  @doc "Reports a position as a playing session does, and returns the row kept."
  @spec position!(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), non_neg_integer(), keyword()) ::
          Events.ResumePosition.t()
  def position!(principal_id, res_id, device_id, position \\ @position, opts \\ []) do
    {:ok, kept} = report(principal_id, res_id, device_id, position, opts)

    kept
  end

  @doc "Reports a position and answers the kept row or the discard reason."
  @spec report(Ecto.UUID.t(), Ecto.UUID.t(), Ecto.UUID.t(), non_neg_integer(), keyword()) ::
          {:ok, Events.ResumePosition.t()} | {:discarded, atom()}
  def report(principal_id, res_id, device_id, position, opts \\ []) do
    Events.report_position(%{
      principal_id: principal_id,
      res_id: res_id,
      device_id: device_id,
      position: position,
      unit: Keyword.get(opts, :unit, :millisecond),
      reported_at: Keyword.get(opts, :reported_at, DateTime.utc_now()),
      sequence: Keyword.get(opts, :sequence, 1),
      playing: Keyword.get(opts, :playing, true)
    })
  end

  @doc "The extent the defaults record."
  @spec extent() :: non_neg_integer()
  def extent, do: @extent

  @spec position() :: non_neg_integer()
  def position, do: @position
end
