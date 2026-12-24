defmodule Pluteus.Repo.Migrations.IndexEveryReferenceToACatalogueRow do
  use Ecto.Migration

  @references [
    acquisitions: [:digital_item_id],
    match_records: [:asset_id, :superseded_by_id],
    duplicate_candidates: [:match_record_id],
    annotations: [:agent_id],
    derivations: [:agent_id],
    analysis_sources: [:digital_item_id],
    release_keys: [:release_manifestation_id, :release_expression_id],
    serial_keys: [:serial_work_id, :serial_manifestation_id],
    narration_keys: [:narration_manifestation_id, :narration_digital_item_id],
    artist_keys: [:artist_id],
    time_span_keys: [:time_span_id],
    issuer_keys: [:issuer_id],
    musicbrainz_artists: [:agent_id],
    stars: [:res_id],
    ratings: [:res_id],
    playlist_entries: [:res_id],
    play_queue_entries: [:res_id],
    now_playing: [:res_id],
    resume_positions: [:res_id],
    continue_dismissals: [:res_id],
    recyclings: [:root_id],
    trust_boundary: [:collective_agent_id]
  ]

  def change do
    for {table, columns} <- @references, column <- columns do
      create index(table, [column])
    end
  end
end
