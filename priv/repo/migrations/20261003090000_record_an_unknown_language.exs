defmodule Pluteus.Repo.Migrations.RecordAnUnknownLanguage do
  use Ecto.Migration

  # spec-01 §7.2: a nomen's language takes three values, which an implementation MUST
  # distinguish: a language, absent, or unknown. Null is absent, so unknown is held in
  # its own column.
  #
  # Unknown is the state a name arrives in from a source that stated no language
  # ([spec-05] §8.1). Resolution treats it as no language.
  #
  # Existing rows default to `false`: their language is null, which is absent (§7.2).
  def change do
    alter table(:nomens) do
      add :language_unknown, :boolean, null: false, default: false
    end

    create constraint(:nomens, :an_unknown_language_is_not_also_stated,
             check: "language IS NULL OR NOT language_unknown"
           )
  end
end
