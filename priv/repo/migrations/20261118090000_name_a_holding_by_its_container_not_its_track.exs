defmodule Pluteus.Repo.Migrations.NameAHoldingByItsContainerNotItsTrack do
  use Ecto.Migration

  # spec-04 §5.1: a stream's tags describe the stream. A placed holding whose container
  # states no title, in a format the ingest registry does not list as keeping its tags on
  # the stream, carries automatic names composed from its first audio track's title — a
  # label such as "JPBD@Japanese" or "French (France)" — on its digital item, its
  # manifestation, the expressions embodied there and their works.
  #
  # Each such name takes, in place of the label, what placement names the holding by: the
  # title a document read with the container states, or else the file's own name without
  # its extension, in normal form C. What follows the label — a language, ", commentary" —
  # is kept. A name a person gave is not automatic and is not touched.
  #
  # Catalog writes are attributed, and the trigger refuses one with no actor. These names
  # are placement's, which acts as the System principal, so the rename is attributed to it.

  def up, do: name_by(:label, :file)

  def down, do: name_by(:file, :label)

  defp name_by(from, to) do
    execute """
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM (#{named()}) n WHERE n.label IS NOT NULL AND n.file = '') THEN
        RAISE EXCEPTION 'a holding named by its track has no file name to be named by';
      END IF;

      IF EXISTS (SELECT 1 FROM (#{named()}) n WHERE n.label IS NOT NULL) THEN
        PERFORM set_config(
          'pluteus.actor',
          (SELECT id::text FROM principals WHERE role = 'system'),
          true
        );

        UPDATE nomens nm
           SET nomen_string = h.#{to} || substr(nm.nomen_string, length(h.#{from}) + 1),
               updated_at = now() AT TIME ZONE 'utc'
          FROM (#{held()}) h
         WHERE nm.res_id = h.res_id
           AND nm.provenance = 'automatic'
           AND left(nm.nomen_string, length(h.#{from})) = h.#{from};
      END IF;
    END $$;
    """
  end

  # Every placed holding in a format that keeps its tags in the container, whose
  # container states no title: the first audio stream's title it was named by, and the
  # name placement gives it.
  defp named do
    """
    SELECT a.digital_item_id,
           d.manifestation_id,
           normalize((SELECT t.value
                        FROM jsonb_each_text(
                               (SELECT s.stream->'tags'
                                  FROM jsonb_array_elements(a.probe->'streams')
                                       WITH ORDINALITY AS s(stream, position)
                                 WHERE s.stream->>'codec_type' = 'audio'
                                 ORDER BY s.position
                                 LIMIT 1)) t
                       WHERE lower(t.key) = 'title'), NFC) AS label,
           normalize(coalesce(a.container_tags->>'title',
                              regexp_replace(regexp_replace(a.inbox_path, '^.*/', ''),
                                             '\\.[^.]*$', '')), NFC) AS file
      FROM acquisitions a
      JOIN digital_items d ON d.id = a.digital_item_id
     WHERE a.state = 'placed'
       AND a.probe->'format'->>'format_name' <> ALL (#{stream_tag_formats()})
       AND NOT EXISTS (SELECT 1
                         FROM jsonb_each_text(coalesce(a.probe->'format'->'tags', '{}'::jsonb)) t
                        WHERE lower(t.key) = 'title')
    """
  end

  # Each res placement named from the holding's title.
  defp held do
    """
    SELECT n.label, n.file, r.res_id
      FROM (#{named()}) n
     CROSS JOIN LATERAL (
           SELECT n.digital_item_id AS res_id
           UNION SELECT n.manifestation_id
           UNION SELECT b.expression_id FROM embodiments b WHERE b.manifestation_id = n.manifestation_id
           UNION SELECT e.work_id
                   FROM embodiments b JOIN expressions e ON e.id = b.expression_id
                  WHERE b.manifestation_id = n.manifestation_id
         ) r
     WHERE n.label IS NOT NULL
    """
  end

  defp stream_tag_formats do
    :pluteus
    |> :code.priv_dir()
    |> Path.join("registries/ingest.json")
    |> File.read!()
    |> Jason.decode!()
    |> get_in(["stream_tags", "of_format"])
    |> Enum.map_join(", ", &("'" <> String.replace(&1, "'", "''") <> "'"))
    |> then(&"ARRAY[#{&1}]::text[]")
  end
end
