defmodule Pluteus.Repo.Migrations.RecordWhatAQueueEntryWasQueuedFrom do
  @moduledoc """
  [spec-10] §12.3: each entry MUST record what it was queued from, so that "clear the rest
  of this release" is answerable without guessing.

  Null means the entry was queued on its own, from nothing.
  """

  use Ecto.Migration

  def change do
    alter table(:play_queue_entries) do
      add :queued_from, references(:res, type: :uuid, on_delete: :nothing)
    end

    create index(:play_queue_entries, [:queued_from])
  end
end
