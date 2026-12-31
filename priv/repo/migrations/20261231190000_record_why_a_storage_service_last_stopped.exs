defmodule Pluteus.Repo.Migrations.RecordWhyAStorageServiceLastStopped do
  use Ecto.Migration

  def change do
    alter table(:storage_services) do
      add :stopped_at, :utc_datetime_usec
      add :stopped_because, :text
    end

    create constraint(:storage_services, :a_stop_has_a_moment_and_a_reason,
             check: "(stopped_at IS NULL) = (stopped_because IS NULL)"
           )
  end
end
