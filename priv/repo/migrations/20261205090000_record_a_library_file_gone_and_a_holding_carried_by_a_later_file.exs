defmodule Pluteus.Repo.Migrations.RecordALibraryFileGoneAndAHoldingCarriedByALaterFile do
  use Ecto.Migration

  @states ~w(recorded stored identified placed vanished)
  @with_superseded @states ++ ~w(superseded)

  def up do
    alter table(:acquisitions) do
      add :missing_since, :utc_datetime_usec
    end

    create constraint(:acquisitions, :only_a_library_file_goes_missing,
             check: "root IS NOT NULL OR missing_since IS NULL"
           )

    drop index(:acquisitions, [:location], name: :acquisitions_location_index)

    create unique_index(:acquisitions, [:location],
             where: "root IS NULL OR inbox_released_at IS NULL",
             name: :acquisitions_location_index
           )

    drop constraint(:acquisitions, :state_must_be_known)
    drop constraint(:acquisitions, :identified_before_placed)
    drop constraint(:acquisitions, :placed_under_a_digital_item)

    create constraint(:acquisitions, :state_must_be_known,
             check: in_list("state", @with_superseded)
           )

    create constraint(:acquisitions, :identified_before_placed,
             check:
               "state NOT IN ('identified', 'placed', 'superseded') OR num_nulls(format, essence, media_class) = 0"
           )

    create constraint(:acquisitions, :placed_under_a_digital_item,
             check: "(state IN ('placed', 'superseded')) = (digital_item_id IS NOT NULL)"
           )
  end

  def down do
    drop constraint(:acquisitions, :placed_under_a_digital_item)
    drop constraint(:acquisitions, :identified_before_placed)
    drop constraint(:acquisitions, :state_must_be_known)

    create constraint(:acquisitions, :state_must_be_known, check: in_list("state", @states))

    create constraint(:acquisitions, :identified_before_placed,
             check:
               "state NOT IN ('identified', 'placed') OR num_nulls(format, essence, media_class) = 0"
           )

    create constraint(:acquisitions, :placed_under_a_digital_item,
             check: "(state = 'placed') = (digital_item_id IS NOT NULL)"
           )

    drop index(:acquisitions, [:location], name: :acquisitions_location_index)
    create unique_index(:acquisitions, [:location], name: :acquisitions_location_index)

    drop constraint(:acquisitions, :only_a_library_file_goes_missing)

    alter table(:acquisitions) do
      remove :missing_since
    end
  end

  defp in_list(column, values) do
    "#{column} IN (#{Enum.map_join(values, ", ", &"'#{&1}'")})"
  end
end
