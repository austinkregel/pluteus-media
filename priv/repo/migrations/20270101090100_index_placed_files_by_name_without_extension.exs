defmodule Pluteus.Repo.Migrations.IndexPlacedFilesByNameWithoutExtension do
  use Ecto.Migration

  def change do
    create index(
             :acquisitions,
             [
               "(coalesce(root, ''))",
               "(normalize(regexp_replace(inbox_path, '([^/])[.][^./]*$', '\\1')))"
             ],
             name: :acquisitions_placed_by_name_without_extension_index,
             where: "state = 'placed'"
           )
  end
end
