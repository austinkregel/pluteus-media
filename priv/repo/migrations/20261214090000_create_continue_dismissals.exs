defmodule Pluteus.Repo.Migrations.CreateContinueDismissals do
  use Ecto.Migration

  def change do
    create table(:continue_dismissals, primary_key: false) do
      add :principal_id, references(:principals, type: :uuid, on_delete: :nothing),
        primary_key: true

      add :res_id, references(:res, type: :uuid, on_delete: :nothing), primary_key: true
      add :dismissed_at, :utc_datetime_usec, null: false

      timestamps(type: :utc_datetime_usec)
    end

    execute(
      """
      CREATE TRIGGER notify_consumption
        AFTER INSERT OR UPDATE OR DELETE ON continue_dismissals
        FOR EACH ROW EXECUTE FUNCTION notify_consumption();
      """,
      "DROP TRIGGER notify_consumption ON continue_dismissals"
    )
  end
end
