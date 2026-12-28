defmodule Pluteus.Repo.Migrations.ReadAgainTheDocumentsReadAsVideo do
  use Ecto.Migration

  @no_streams ~w(
    fmt/14 fmt/15 fmt/16 fmt/17 fmt/18 fmt/19 fmt/20 fmt/95 fmt/101 fmt/276 fmt/354
    fmt/476 fmt/477 fmt/478 fmt/479 fmt/480 fmt/481 fmt/483 fmt/613 fmt/1069 fmt/1218
    x-fmt/111 x-fmt/263
  )

  def up do
    execute """
    UPDATE acquisitions
       SET state = 'stored',
           format = NULL,
           category = NULL,
           examined_among = NULL,
           updated_at = now() AT TIME ZONE 'utc'
     WHERE state IN ('stored', 'identified')
       AND media_class IN ('audio', 'video')
       AND format IN (#{Enum.map_join(@no_streams, ", ", &"'#{&1}'")})
    """
  end

  def down, do: :ok
end
