defmodule Pluteus.Repo.Migrations.TellAnAugmentationFromTheContent do
  @moduledoc """
  spec-01 §5.3 names three kinds of aggregate: collections, augmentations and parallel
  expressions. A commentary is an expression of a work of its own embodied in the film's
  manifestation (spec-04 §6.5). A dub is a parallel expression of the film itself. Both are
  rows in `embodiments`; `augmentation` records which.

  An augmenting expression's work has no manifestation of its own: it is a track of someone
  else's holding.

  Existing rows default to `false`.
  """

  use Ecto.Migration

  def change do
    alter table(:embodiments) do
      add :augmentation, :boolean, null: false, default: false
    end
  end
end
