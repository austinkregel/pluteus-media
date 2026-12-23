defmodule Pluteus.Repo.Migrations.KeepAPositionPerDevice do
  use Ecto.Migration

  @units ~w(millisecond character word page)

  def up do
    execute("DELETE FROM resume_positions")

    drop constraint(:resume_positions, :position_is_not_negative)

    execute("ALTER TABLE resume_positions DROP CONSTRAINT resume_positions_pkey")

    rename table(:resume_positions), :position_ms, to: :position

    alter table(:resume_positions) do
      add :device_id, own_device(), null: false
      add :unit, :string, null: false
      add :reported_at, :utc_datetime_usec, null: false
      add :sequence, :bigint, null: false
      add :playing, :boolean, null: false
    end

    execute("ALTER TABLE resume_positions ADD PRIMARY KEY (principal_id, res_id, device_id)")

    create constraint(:resume_positions, :position_is_not_negative, check: "position >= 0")
    create constraint(:resume_positions, :sequence_is_not_negative, check: "sequence >= 0")

    create constraint(:resume_positions, :unit_must_be_known,
             check: "unit IN (#{in_list(@units)})"
           )

    create index(:resume_positions, [:principal_id, :reported_at])
  end

  def down do
    drop index(:resume_positions, [:principal_id, :reported_at])

    drop constraint(:resume_positions, :unit_must_be_known)
    drop constraint(:resume_positions, :sequence_is_not_negative)
    drop constraint(:resume_positions, :position_is_not_negative)

    execute("ALTER TABLE resume_positions DROP CONSTRAINT resume_positions_pkey")

    execute("DELETE FROM resume_positions")

    alter table(:resume_positions) do
      remove :playing
      remove :sequence
      remove :reported_at
      remove :unit
      remove :device_id
    end

    rename table(:resume_positions), :position, to: :position_ms

    execute("ALTER TABLE resume_positions ADD PRIMARY KEY (principal_id, res_id)")

    create constraint(:resume_positions, :position_is_not_negative, check: "position_ms >= 0")
  end

  defp own_device do
    references(:devices,
      type: :uuid,
      with: [principal_id: :principal_id],
      on_delete: :nothing
    )
  end

  defp in_list(values), do: Enum.map_join(values, ", ", &"'#{&1}'")
end
