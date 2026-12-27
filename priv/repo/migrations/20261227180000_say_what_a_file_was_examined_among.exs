defmodule Pluteus.Repo.Migrations.SayWhatAFileWasExaminedAmong do
  use Ecto.Migration

  def change do
    alter table(:acquisitions) do
      add :examined_among, :string
    end
  end
end
