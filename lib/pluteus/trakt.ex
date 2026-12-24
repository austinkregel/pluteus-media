defmodule Pluteus.Trakt do
  @moduledoc "Brings a Trakt export's plays, paused titles and ratings into a principal's own record."

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.Extent
  alias Pluteus.Consumption
  alias Pluteus.Events
  alias Pluteus.Events.Thresholds
  alias Pluteus.Ingest.Place
  alias Pluteus.Principals
  alias Pluteus.Repo
  alias Pluteus.Trakt.Export
  alias Pluteus.Trakt.Holdings

  @device "Trakt"

  @type left_out :: %{
          kind: :play | :pause | :rating,
          subject: Export.subject(),
          reason: Holdings.unmatched() | Thresholds.outcome() | :already_recorded
        }

  @type plan :: %{
          plays: [%{res_id: Ecto.UUID.t(), at: DateTime.t(), subject: Export.subject()}],
          paused: [
            %{
              res_id: Ecto.UUID.t(),
              at: DateTime.t(),
              position_ms: non_neg_integer(),
              subject: Export.subject()
            }
          ],
          ratings: [%{res_id: Ecto.UUID.t(), rating: 1..5, subject: Export.subject()}],
          left_out: [left_out()]
        }

  @doc "What recording an export would add to a principal's record, and what it leaves out."
  @spec plan(Ecto.UUID.t(), Export.t()) :: plan()
  def plan(principal_id, export) do
    holdings =
      [export.plays, export.paused, export.ratings]
      |> Enum.concat()
      |> Enum.map(& &1.subject)
      |> Holdings.of()

    events = Events.for_principal(principal_id)

    {plays, plays_out} = plays(export.plays, holdings, events)
    {paused, paused_out} = paused(export.paused, holdings, principal_id, events)
    {ratings, ratings_out} = ratings(export.ratings, holdings, principal_id)

    %{
      plays: plays,
      paused: paused,
      ratings: ratings,
      left_out: plays_out ++ paused_out ++ ratings_out
    }
  end

  @doc "Records everything a plan holds, or nothing."
  @spec record(Ecto.UUID.t(), plan()) :: :ok
  def record(principal_id, plan) do
    {:ok, :ok} =
      Repo.transaction(fn ->
        for play <- plan.plays,
            do: {:ok, _event} = Events.record(principal_id, play.res_id, "played", play.at)

        for rated <- plan.ratings,
            do: {:ok, _rating} = Consumption.rate(principal_id, rated.res_id, rated.rating)

        record_paused(principal_id, plan.paused)
      end)

    :ok
  end

  @doc "A rating out of ten as one out of five, halves rounded up."
  @spec out_of_five(1..10) :: 1..5
  def out_of_five(rating) when rating in 1..10, do: div(rating + 1, 2)

  defp plays(plays, holdings, events) do
    recorded =
      for %{type: "played"} = event <- events,
          into: MapSet.new(),
          do: {event.res_id, DateTime.to_unix(event.occurred_at, :microsecond)}

    {plays, {_recorded, left_out}} =
      Enum.flat_map_reduce(plays, {recorded, []}, fn play, {recorded, left_out} ->
        with {:ok, res_id} <- Holdings.find(holdings, play.subject),
             key = {res_id, DateTime.to_unix(play.at, :microsecond)},
             {:unmatched, false} <- {:unmatched, key in recorded and :already_recorded} do
          {[Map.put(play, :res_id, res_id)], {MapSet.put(recorded, key), left_out}}
        else
          {:unmatched, reason} ->
            {[], {recorded, [left_out(:play, play.subject, reason) | left_out]}}
        end
      end)

    {plays, Enum.reverse(left_out)}
  end

  defp paused(paused, holdings, principal_id, events) do
    split(paused, :pause, fn pause ->
      with {:ok, res_id} <- Holdings.find(holdings, pause.subject),
           :ok <- unanswered(principal_id, res_id, pause.at, events) do
        positioned(pause, res_id)
      end
    end)
  end

  defp unanswered(principal_id, res_id, at, events) do
    positions = for p <- Events.positions_for(principal_id, res_id), do: p.reported_at
    finished = for e <- events, e.res_id == res_id, do: e.occurred_at

    if Enum.any?(positions ++ finished, &(DateTime.compare(&1, at) != :lt)),
      do: {:unmatched, :already_recorded},
      else: :ok
  end

  defp positioned(pause, res_id) do
    category = res_id |> Catalog.work_of() |> Catalog.category_of(Place.category_scheme())

    extent =
      case Addressing.get_extent(res_id, :millisecond) do
        nil -> nil
        %Extent{magnitude: magnitude} -> magnitude
      end

    position = extent && round(extent * pause.percent / 100)

    case Thresholds.weigh(category, position || 0, extent) do
      :keep -> {:ok, Map.merge(pause, %{res_id: res_id, position_ms: position})}
      outcome -> {:unmatched, outcome}
    end
  end

  defp ratings(ratings, holdings, principal_id) do
    split(ratings, :rating, fn rated ->
      with {:ok, res_id} <- Holdings.find(holdings, rated.subject),
           :ok <- unrated(principal_id, res_id) do
        {:ok, %{res_id: res_id, rating: out_of_five(rated.rating), subject: rated.subject}}
      end
    end)
  end

  defp unrated(principal_id, res_id) do
    if Consumption.ratings(principal_id, [res_id]) == %{},
      do: :ok,
      else: {:unmatched, :already_recorded}
  end

  defp split(entries, kind, decide) do
    decided = Enum.map(entries, &{&1, decide.(&1)})

    {for({_entry, {:ok, kept}} <- decided, do: kept),
     for({entry, {:unmatched, reason}} <- decided, do: left_out(kind, entry.subject, reason))}
  end

  defp left_out(kind, subject, reason), do: %{kind: kind, subject: subject, reason: reason}

  defp record_paused(_principal_id, []), do: :ok

  defp record_paused(principal_id, paused) do
    device_id = device(principal_id)

    for pause <- paused do
      {:ok, _position} =
        Events.report_position(%{
          principal_id: principal_id,
          res_id: pause.res_id,
          device_id: device_id,
          position: pause.position_ms,
          unit: :millisecond,
          reported_at: pause.at,
          sequence: 0,
          playing: false
        })
    end

    :ok
  end

  defp device(principal_id) do
    case Enum.find(Principals.devices_of(principal_id), &(&1.label == @device)) do
      nil ->
        {:ok, %{device: device}} = Principals.bind_device(principal_id, @device, [])
        device.id

      device ->
        device.id
    end
  end
end
