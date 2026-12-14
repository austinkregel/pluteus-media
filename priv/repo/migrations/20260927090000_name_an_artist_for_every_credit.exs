defmodule Pluteus.Repo.Migrations.NameAnArtistForEveryCredit do
  use Ecto.Migration

  # spec-01 §3.1. An agent known by the name it performs or is credited under, whose
  # subclass (person or collective agent) is not yet determined.
  @kinds ~w(res work expression manifestation item digital_item asset person collective_agent
            artist nomen place time_span address annotation)
  @prior_kinds @kinds -- ~w(artist)
  @agents ~w(person collective_agent artist)
  @prior_agents @agents -- ~w(artist)

  def up do
    drop constraint(:res, :kind_must_be_known)
    create constraint(:res, :kind_must_be_known, check: in_list("kind", @kinds))

    # Narrowing an artist is the only change of kind permitted. The trigger refuses any
    # other change, for writes from any path.
    execute """
    CREATE FUNCTION refuse_kind_change() RETURNS trigger AS $$
    BEGIN
      IF NEW.kind <> OLD.kind
         AND NOT (OLD.kind = 'artist' AND NEW.kind IN ('person', 'collective_agent')) THEN
        RAISE EXCEPTION 'a res does not change kind: % to %', OLD.kind, NEW.kind;
      END IF;

      RETURN NEW;
    END;
    $$ LANGUAGE plpgsql;
    """

    execute """
    CREATE TRIGGER refuse_kind_change
      BEFORE UPDATE ON res
      FOR EACH ROW EXECUTE FUNCTION refuse_kind_change();
    """

    drop constraint(:credits, :credited_agent_is_an_agent)

    create constraint(:credits, :credited_agent_is_an_agent,
             check: "agent_kind IS NULL OR #{in_list("agent_kind", @agents)}"
           )

    drop constraint(:work_creators, :creator_is_an_agent)
    create constraint(:work_creators, :creator_is_an_agent, check: in_list("agent_kind", @agents))

    # Narrowing an artist to a person or a collective agent changes its kind. The rows
    # naming it repeat that kind under a composite key and follow the change.
    follow_kind(:credits, :agent_id, true)
    follow_kind(:work_creators, :agent_id, true)

    # spec-04 §6.4. The key each artist was created under: its MusicBrainz
    # artist identifier, or its name where it carries none. The key is unique, so two
    # placements naming one artist create one artist. The reference is to res, which
    # survives a purge as a tombstone.
    create table(:artist_keys, primary_key: false) do
      add :key, :text, primary_key: true
      add :artist_id, references(:res, type: :uuid, on_delete: :nothing)

      timestamps(type: :utc_datetime_usec)
    end
  end

  def down do
    drop table(:artist_keys)

    execute "DROP TRIGGER refuse_kind_change ON res"
    execute "DROP FUNCTION refuse_kind_change()"

    follow_kind(:work_creators, :agent_id, false)
    follow_kind(:credits, :agent_id, false)

    drop constraint(:work_creators, :creator_is_an_agent)

    create constraint(:work_creators, :creator_is_an_agent,
             check: in_list("agent_kind", @prior_agents)
           )

    drop constraint(:credits, :credited_agent_is_an_agent)

    create constraint(:credits, :credited_agent_is_an_agent,
             check: "agent_kind IS NULL OR #{in_list("agent_kind", @prior_agents)}"
           )

    drop constraint(:res, :kind_must_be_known)
    create constraint(:res, :kind_must_be_known, check: in_list("kind", @prior_kinds))
  end

  defp follow_kind(table, column, cascade?) do
    on_update = if cascade?, do: " ON UPDATE CASCADE", else: ""

    execute "ALTER TABLE #{table} DROP CONSTRAINT #{table}_#{column}_fkey"

    execute """
    ALTER TABLE #{table} ADD CONSTRAINT #{table}_#{column}_fkey
      FOREIGN KEY (#{column}, agent_kind) REFERENCES res(id, kind)#{on_update}
    """
  end

  defp in_list(column, values) do
    "#{column} IN (#{Enum.map_join(values, ", ", &"'#{&1}'")})"
  end
end
