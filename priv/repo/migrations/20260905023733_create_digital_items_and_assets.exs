defmodule Pluteus.Repo.Migrations.CreateDigitalItemsAndAssets do
  use Ecto.Migration

  @role_classes ~w(acquired normalized redundant derived)

  def change do
    create table(:digital_items, primary_key: false) do
      add :id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      add :manifestation_id, references(:manifestations, type: :uuid, on_delete: :nothing),
        null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:digital_items, [:manifestation_id])

    create table(:assets, primary_key: false) do
      add :id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true

      add :digital_item_id, references(:digital_items, type: :uuid, on_delete: :nothing),
        null: false

      add :role_class, :string, null: false
      add :role, :string, null: false
      add :location, :text, null: false

      add :part_sequence, :integer

      timestamps(type: :utc_datetime_usec)
    end

    create index(:assets, [:digital_item_id])
    create index(:assets, [:role_class])

    create constraint(:assets, :role_class_must_be_known,
             check: "role_class IN (#{Enum.map_join(@role_classes, ", ", &"'#{&1}'")})"
           )

    alter table(:aggregations) do
      add :arrangement, :integer
    end
  end
end
