defmodule Pluteus.Repo.Migrations.CreatePrincipalsAndEvents do
  use Ecto.Migration

  @agent_kinds ~w(person collective_agent)

  def change do
    create table(:principals, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :role, :string, null: false

      add :person_kind, :string

      timestamps(type: :utc_datetime_usec)
    end

    alter table(:principals) do
      add :person_id,
          references(:res,
            type: :uuid,
            column: :id,
            with: [person_kind: :kind],
            on_delete: :nothing
          )
    end

    create constraint(:principals, :person_link_is_whole,
             check: "(person_id IS NULL) = (person_kind IS NULL)"
           )

    create constraint(:principals, :principal_stands_for_a_person,
             check: "person_kind IS NULL OR person_kind = 'person'"
           )

    create unique_index(:principals, [:person_id])

    create table(:principal_identities, primary_key: false) do
      add :id, :uuid, primary_key: true

      add :principal_id, references(:principals, type: :uuid, on_delete: :nothing), null: false

      add :issuer, :text, null: false
      add :subject, :text, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:principal_identities, [:issuer, :subject])
    create index(:principal_identities, [:principal_id])

    create table(:events, primary_key: false) do
      add :id, :uuid, primary_key: true

      add :principal_id, references(:principals, type: :uuid, on_delete: :nothing), null: false
      add :res_id, references(:res, type: :uuid, on_delete: :nothing), null: false

      add :type, :string, null: false
      add :occurred_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create index(:events, [:principal_id, :occurred_at])
    create index(:events, [:res_id])

    create table(:resume_positions, primary_key: false) do
      add :principal_id, references(:principals, type: :uuid, on_delete: :nothing),
        primary_key: true,
        null: false

      add :res_id, references(:res, type: :uuid, on_delete: :nothing),
        primary_key: true,
        null: false

      add :position_ms, :bigint, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:resume_positions, :position_is_not_negative, check: "position_ms >= 0")

    alter table(:nomens) do
      add :assigner_kind, :string
    end

    execute(
      "ALTER TABLE nomens DROP CONSTRAINT nomens_assigner_id_fkey",
      "ALTER TABLE nomens ADD CONSTRAINT nomens_assigner_id_fkey" <>
        " FOREIGN KEY (assigner_id) REFERENCES res(id)"
    )

    execute(
      "ALTER TABLE nomens ADD CONSTRAINT nomens_assigner_id_fkey" <>
        " FOREIGN KEY (assigner_id, assigner_kind) REFERENCES res(id, kind)",
      "ALTER TABLE nomens DROP CONSTRAINT nomens_assigner_id_fkey"
    )

    create constraint(:nomens, :assigner_link_is_whole,
             check: "(assigner_id IS NULL) = (assigner_kind IS NULL)"
           )

    create constraint(:nomens, :assigner_is_an_agent,
             check:
               "assigner_kind IS NULL OR assigner_kind IN " <>
                 "(#{Enum.map_join(@agent_kinds, ", ", &"'#{&1}'")})"
           )
  end
end
