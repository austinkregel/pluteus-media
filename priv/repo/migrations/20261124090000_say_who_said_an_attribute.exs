defmodule Pluteus.Repo.Migrations.SayWhoSaidAnAttribute do
  use Ecto.Migration

  # spec-10 §15.3: a value a person asserted is told apart from one a tool produced. A
  # §6.5 attribute a member records is keyed here by its name, with who said it and when;
  # an attribute with no entry was written by placement.
  def change do
    alter table(:expressions) do
      add :attributes_said, :map, null: false, default: %{}
    end

    alter table(:works) do
      add :attributes_said, :map, null: false, default: %{}
    end
  end
end
