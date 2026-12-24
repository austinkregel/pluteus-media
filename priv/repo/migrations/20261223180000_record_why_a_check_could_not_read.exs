defmodule Pluteus.Repo.Migrations.RecordWhyACheckCouldNotRead do
  use Ecto.Migration

  def change do
    alter table(:verifications) do
      add :reason, :text
    end

    create constraint(:verifications, :only_an_unreadable_check_has_a_reason,
             check: "reason IS NULL OR outcome = 'unreadable'"
           )
  end
end
