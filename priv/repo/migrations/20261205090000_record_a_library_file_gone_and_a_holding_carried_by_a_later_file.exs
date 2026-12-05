defmodule Pluteus.Repo.Migrations.RecordALibraryFileGoneAndAHoldingCarriedByALaterFile do
  use Ecto.Migration

  @states ~w(recorded stored identified placed vanished)
  @with_superseded @states ++ ~w(superseded)

  def up do
    # spec-04 §4.9. Since when a file adopted in a library root has been missing from the
    # path it was recorded at: removed by whatever maintains the root, or replaced there
    # by a different file. The inbox's files are in primary storage once taken, so only a
    # library acquisition is ever missing.
    alter table(:acquisitions) do
      add :missing_since, :utc_datetime_usec
    end

    create constraint(:acquisitions, :only_a_library_file_goes_missing,
             check: "root IS NOT NULL OR missing_since IS NULL"
           )

    # §4.9. A file replaced at its path is a new acquisition at the location the replaced
    # one's record keeps, as the record of where those bytes were. One record claims a
    # library path at a time; a location in primary storage is derived from the record's
    # own identifier, and is never anyone else's.
    drop index(:acquisitions, [:location], name: :acquisitions_location_index)

    create unique_index(:acquisitions, [:location],
             where: "root IS NULL OR inbox_released_at IS NULL",
             name: :acquisitions_location_index
           )

    # §4.9. An acquisition whose holding a later file now carries keeps the digital item
    # it was placed under, as the record of what arrived, and is no longer `placed`: every
    # reader asking which file carries a holding asks for the placed one.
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
