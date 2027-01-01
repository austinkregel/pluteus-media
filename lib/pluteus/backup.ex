defmodule Pluteus.Backup do
  @moduledoc "Classifies the catalogue's tables and assets for backup."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Annotations.Annotation
  alias Pluteus.Catalog.Address
  alias Pluteus.Catalog.Asset
  alias Pluteus.Catalog.AssetRole
  alias Pluteus.Catalog.Verification
  alias Pluteus.Storage

  @whole ~w(
    res nomens works expressions manifestations items embodiments work_parts
    manifestation_parts work_inspirations
    aggregations digital_items extents associations principals
    principal_identities principal_preferences principal_expression_choices
    events platform_events resume_positions recyclings recycled_res
    tombstones reconstructions duplicate_candidates bulk_changes schema_migrations
    trust_boundary devices device_credentials audit_records catalog_writes work_creators
    acquisitions ingest_findings categories release_keys artist_keys serial_keys
    narration_keys time_span_keys issuer_keys
    analysis_sources credits musicbrainz_artists match_records source_agents place_keys
    stars ratings playlists playlist_entries play_queues play_queue_entries continue_dismissals
    oidc_registrations storage_services said_runs said_files
  )

  @selected ~w(assets asset_roles verifications addresses annotations)

  @excluded ~w(
    tool_versions derivations inbox_sightings library_sightings now_playing
    presentation_assets presentation_evictions sound_indexes sound_vectors
    storage_readings
  )

  @queue ~w(oban_jobs oban_peers schema_migrations)

  @corpora ~w(
    corpus_snapshots schema_migrations
    geonames.places geonames.admin1 geonames.admin2 geonames.countries
    musicbrainz.recording musicbrainz.recording_gid_redirect
    musicbrainz.track musicbrainz.track_gid_redirect
    musicbrainz.medium musicbrainz.medium_cdtoc musicbrainz.cdtoc
    musicbrainz.release musicbrainz.release_gid_redirect
    musicbrainz.release_group musicbrainz.release_group_gid_redirect
    musicbrainz.work musicbrainz.work_gid_redirect
    musicbrainz.isrc
    open_library.edition_isbn open_library.edition_work open_library.redirect
    imdb.title imdb.episode
  )

  @doc "Classifies every table of the catalogue's database as whole, selected or excluded."
  @spec classification() :: %{String.t() => :whole | :selected | :excluded}
  def classification do
    Map.new(
      Enum.map(@whole, &{&1, :whole}) ++
        Enum.map(@selected, &{&1, :selected}) ++ Enum.map(@excluded, &{&1, :excluded})
    )
  end

  @doc "Classifies every table of the queue's database as excluded."
  @spec queue_classification() :: %{String.t() => :excluded}
  def queue_classification, do: Map.new(@queue, &{&1, :excluded})

  @doc "Classifies every table of the corpora's database as excluded."
  @spec corpus_classification() :: %{String.t() => :excluded}
  def corpus_classification, do: Map.new(@corpora, &{&1, :excluded})

  @doc "The rows of a partly backed-up table that the backup holds."
  @spec selection(String.t()) :: Ecto.Query.t()
  def selection("assets"), do: backed_up_assets()

  def selection("asset_roles") do
    from r in AssetRole, where: r.asset_id in subquery(backed_up_asset_ids())
  end

  def selection("verifications") do
    from v in Verification, where: v.asset_id in subquery(backed_up_asset_ids())
  end

  def selection("addresses"), do: from(a in Address, where: is_nil(a.derivation_id))
  def selection("annotations"), do: from(a in Annotation, where: not is_nil(a.principal_id))

  @doc "The assets whose bytes the backup copies."
  @spec bytes() :: Ecto.Query.t()
  def bytes do
    from a in backed_up_assets(), where: not like(a.location, ^Storage.library_pattern())
  end

  defp backed_up_assets do
    from a in Asset, where: a.id in subquery(backed_up_asset_ids())
  end

  defp backed_up_asset_ids do
    from r in AssetRole,
      where: r.role_class in [:acquired, :normalized],
      distinct: true,
      select: r.asset_id
  end
end
