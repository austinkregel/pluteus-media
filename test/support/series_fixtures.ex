defmodule Pluteus.SeriesFixtures do
  @moduledoc """
  A television series and moving images, acquired, placed and normalized.
  """

  import Pluteus.IngestFixtures

  alias Pluteus.Catalog
  alias Pluteus.Catalog.Addressing
  alias Pluteus.Catalog.DigitalItem
  alias Pluteus.Catalog.Grouping
  alias Pluteus.Ingest
  alias Pluteus.Ingest.Normalize
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo

  # §13.2 keeps no position in anything much shorter.
  @half_an_hour 1_800_000

  @type placed :: %{work: Ecto.UUID.t(), res: Ecto.UUID.t()}

  @doc """
  How long each episode is recorded as running.
  """
  @spec half_an_hour() :: pos_integer()
  def half_an_hour, do: @half_an_hour

  @doc """
  Episodes a match file names and numbers, in their order, and the series that gathers
  them. A name begins with its season and its number: "101 - Pilot.mkv".
  """
  @spec series!(String.t(), [String.t(), ...]) :: %{
          series: Ecto.UUID.t(),
          episodes: [placed(), ...]
        }
  def series!(inbox, file_names) do
    prefix = unique_prefix()

    for name <- file_names,
        do: drop!(inbox, "#{prefix}/Season 01/#{name}", media!(:film))

    numbered =
      for <<season::binary-size(1), episode::binary-size(2), _rest::binary>> = name <- file_names,
          do: "Episode: S0#{season}E#{episode}: Season 01/#{name}\n"

    drop!(inbox, "#{prefix}/.plexmatch", "Title: Pinwheel\nYear: 1982\n#{numbered}")

    episodes = placed!(inbox)

    for %{work: work, res: res} <- episodes do
      "television_episode" = Catalog.category_of(work, Place.category_scheme())
      {:ok, _extent} = Addressing.record_extent(res, :millisecond, @half_an_hour)
    end

    [series] = episodes |> Enum.map(&Grouping.grouping_of(&1.work)) |> Enum.uniq()

    %{series: series, episodes: episodes}
  end

  @doc """
  The moving images in the inbox, placed and normalized, by the order of their paths.
  """
  @spec placed!(String.t()) :: [placed()]
  def placed!(inbox) do
    ids = inbox |> acquire_settled!() |> acquired()
    place_all!(inbox)
    Normalize.normalize_due()

    ids
    |> Enum.map(&Ingest.get_acquisition!/1)
    |> Enum.filter(&(&1.media_class == :video))
    |> Enum.sort_by(& &1.inbox_path)
    |> Enum.map(fn acquisition ->
      res = Repo.get!(DigitalItem, acquisition.digital_item_id).manifestation_id

      %{work: Catalog.work_of(res), res: res}
    end)
  end
end
