defmodule Pluteus.Repo.Migrations.CreateRes do
  use Ecto.Migration

  @kinds ~w(
    res
    work
    expression
    manifestation
    item
    digital_item
    asset
    person
    collective_agent
    nomen
    place
    time_span
  )

  def change do
    create table(:res, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :kind, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:res, :kind_must_be_known,
             check: "kind IN (#{Enum.map_join(@kinds, ", ", &"'#{&1}'")})"
           )

    create index(:res, [:kind])
  end
end
