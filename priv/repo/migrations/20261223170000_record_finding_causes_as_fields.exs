defmodule Pluteus.Repo.Migrations.RecordFindingCausesAsFields do
  use Ecto.Migration

  @encoded_keys ["reason", "refusal", "unreadable", "stopped"]

  def up do
    %{rows: rows} =
      repo().query!(
        "SELECT id, kind, key, detail->>key FROM ingest_findings, unnest($1::text[]) AS key " <>
          "WHERE detail ? key",
        [@encoded_keys]
      )

    for [id, kind, key, value] <- rows, encoded?(value) do
      fields = fields!(kind, key, value)

      repo().query!(
        "UPDATE ingest_findings SET detail = (detail - $2::text) || $3::jsonb WHERE id = $1",
        [id, key, fields]
      )
    end
  end

  defp encoded?(value), do: String.starts_with?(value, [":", "%{", "{", "\"", "[", "~c"])

  defp fields!(_kind, _key, ":no_samples_decoded"), do: %{"samples" => 0}

  defp fields!(kind, key, value) do
    case Code.string_to_quoted!(value, existing_atoms_only: true) do
      exception when is_binary(exception) ->
        %{"exception" => exception}

      {:%{}, _meta, [{"detail", {:%{}, _inner, said}}]} ->
        %{
          "output" =>
            Enum.map_join(said, "\n", fn {_name, words} when is_binary(words) -> words end)
        }

      unknown ->
        raise "#{kind} records #{key} as #{value}, which parses as #{inspect(unknown)}, " <>
                "a shape this migration does not rewrite"
    end
  end
end
