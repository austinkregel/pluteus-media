defmodule Pluteus.Repo.Migrations.IdentifyOnlyWithACategory do
  use Ecto.Migration

  def up do
    execute """
    UPDATE acquisitions SET state = 'stored', updated_at = now()
    WHERE state = 'identified' AND category IS NULL
    """

    create constraint(:acquisitions, :identified_with_a_category,
             check: "state <> 'identified' OR category IS NOT NULL"
           )
  end

  def down do
    drop constraint(:acquisitions, :identified_with_a_category)
  end
end
