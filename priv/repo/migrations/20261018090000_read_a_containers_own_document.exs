defmodule Pluteus.Repo.Migrations.ReadAContainersOwnDocument do
  use Ecto.Migration

  # spec-04 §6.9 criterion 35. A metadata document the registry names inside a container is
  # read at identification as an embedded tag, and is stored on the acquisition beside the
  # probe.
  #
  # The column holds what a document inside the container stated. An empty map means no
  # document was read.
  def change do
    alter table(:acquisitions) do
      add :container_tags, :map, null: false, default: "{}"
    end
  end
end
