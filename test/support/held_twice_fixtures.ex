defmodule Pluteus.HeldTwiceFixtures do
  @moduledoc "Library files of stated bytes, catalogued as episodes, films, tracks, books and covers."

  alias Pluteus.Assets
  alias Pluteus.Catalog
  alias Pluteus.Catalog.Measurement
  alias Pluteus.Ingest.Acquisition
  alias Pluteus.Ingest.Place
  alias Pluteus.Repo

  @size 1_000

  @type held :: %{
          work: Ecto.UUID.t(),
          expression: Ecto.UUID.t(),
          manifestation: Ecto.UUID.t(),
          holding: Ecto.UUID.t(),
          asset: Ecto.UUID.t()
        }

  @type whole :: %{work: Ecto.UUID.t(), manifestation: Ecto.UUID.t()}

  @doc "The size of each file, unless one is stated."
  @spec size() :: pos_integer()
  def size, do: @size

  @doc "A series with nothing in it."
  @spec series!(String.t()) :: whole()
  def series!(name), do: whole!(name, "television_series")

  @doc "An episode of a series, at its season and number or at none, held as the file at a path."
  @spec episode!(whole(), {pos_integer(), pos_integer()} | nil, String.t(), String.t(), keyword()) ::
          held()
  def episode!(series, numbered, title, path, opts) do
    episode = held!(title, "television_episode", path, opts)
    position = with {season, number} <- numbered, do: season * 1_000 + number

    {:ok, _} =
      Catalog.add_manifestation_part(series.manifestation, episode.manifestation, position)

    episode
  end

  @doc "An album of one disc, with nothing on it."
  @spec album!(String.t()) :: %{
          work: Ecto.UUID.t(),
          manifestation: Ecto.UUID.t(),
          disc: Ecto.UUID.t()
        }
  def album!(name) do
    album = whole!(name, "album")
    {:ok, %{manifestation: disc}} = Catalog.add_manifestation(album.expression, name)
    {:ok, _} = Catalog.add_manifestation_part(album.manifestation, disc.id, 1)

    Map.put(album, :disc, disc.id)
  end

  @doc "A track of an album, held as the file at a path."
  @spec track!(map(), pos_integer(), String.t(), String.t(), keyword()) :: held()
  def track!(album, number, title, path, opts) do
    track =
      held!(title, "music_recording", path, [media_class: :audio, format: "fmt/279"] ++ opts)

    {:ok, _} = Catalog.add_manifestation_part(album.disc, track.manifestation, number)

    track
  end

  @doc "A cover describing a manifestation, held as the file at a path."
  @spec cover!(Ecto.UUID.t(), String.t(), keyword()) :: held()
  def cover!(described, path, opts) do
    cover =
      held!(
        stem(path),
        "cover_art",
        path,
        [media_class: :companion, companion_kind: "cover_art", format: "fmt/43"] ++ opts
      )

    {:ok, _} =
      Catalog.associate(
        cover.manifestation,
        described,
        Place.companion_link("cover_art"),
        :automatic
      )

    cover
  end

  @doc "A work of a category held as the library file at a path, its first segment the root's name."
  @spec held!(String.t(), String.t(), String.t(), keyword()) :: held()
  def held!(title, category, path, opts) do
    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work(title)

    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)
    {:ok, %{digital_item: holding}} = Catalog.create_digital_item(manifestation.id, title)

    %{
      work: work.id,
      expression: expression.id,
      manifestation: manifestation.id,
      holding: holding.id,
      asset: filed!(holding.id, path, opts)
    }
  end

  defp filed!(holding, path, opts) do
    [root | below] = Path.split(path)
    relative = Path.join(below)
    format = Keyword.get(opts, :format, "fmt/569")

    measured = %Measurement{
      location: "library:#{root}:#{relative}",
      size: Keyword.get(opts, :size, @size),
      digest: opts |> Keyword.fetch!(:bytes) |> digest(),
      digest_algorithm: "sha256",
      format: format
    }

    {:ok, %{asset: asset}} =
      Catalog.create_asset(
        holding,
        %{
          location: measured.location,
          measurement: measured,
          essence: :lossy,
          verification_interval_seconds: 86_400,
          roles: [%{role_class: :acquired, role: "original"}]
        },
        Path.basename(relative)
      )

    {:ok, _} = Assets.adopt_as_normalized(asset.id, "standardized-master")

    Repo.insert!(%Acquisition{
      id: asset.id,
      root: root,
      inbox_path: relative,
      inbox_directory: Path.dirname(relative),
      location: measured.location,
      state: :placed,
      size: measured.size,
      digest: measured.digest,
      digest_algorithm: measured.digest_algorithm,
      sample: measured.digest,
      mtime: 1,
      format: format,
      essence: :lossy,
      media_class: Keyword.get(opts, :media_class, :video),
      companion_kind: opts[:companion_kind],
      container_tags: %{},
      missing_since: opts[:missing_since],
      digital_item_id: holding
    })

    asset.id
  end

  defp whole!(name, category) do
    {:ok, %{work: work, expression: expression, manifestation: manifestation}} =
      Catalog.create_work(name)

    {:ok, _} = Catalog.categorize(work.id, Place.category_scheme(), category, :automatic)

    %{work: work.id, expression: expression.id, manifestation: manifestation.id}
  end

  defp digest(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
  defp stem(path), do: path |> Path.basename() |> Path.rootname()
end
