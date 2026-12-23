defmodule Pluteus.Corpus.Repo.Migrations.HoldTheGeonamesGazetteer do
  use Ecto.Migration

  def up do
    execute "CREATE EXTENSION IF NOT EXISTS cube"
    execute "CREATE EXTENSION IF NOT EXISTS earthdistance"

    execute "CREATE SCHEMA geonames"

    create table(:places, prefix: "geonames", primary_key: false) do
      add :geonameid, :integer, primary_key: true
      add :name, :text, null: false
      add :asciiname, :text
      add :alternatenames, :text
      add :latitude, :float, null: false
      add :longitude, :float, null: false
      add :feature_class, :text
      add :feature_code, :text
      add :country_code, :text
      add :cc2, :text
      add :admin1_code, :text
      add :admin2_code, :text
      add :admin3_code, :text
      add :admin4_code, :text
      add :population, :bigint
      add :elevation, :integer
      add :dem, :integer
      add :timezone, :text
      add :modified_on, :date
    end

    execute """
    CREATE INDEX places_populated_by_position ON geonames.places
      USING gist (ll_to_earth(latitude, longitude))
      WHERE feature_class = 'P'
    """

    create table(:admin1, prefix: "geonames", primary_key: false) do
      add :code, :text, primary_key: true
      add :name, :text, null: false
      add :asciiname, :text
      add :geonameid, :integer, null: false
    end

    create table(:admin2, prefix: "geonames", primary_key: false) do
      add :code, :text, primary_key: true
      add :name, :text, null: false
      add :asciiname, :text
      add :geonameid, :integer, null: false
    end
  end

  def down do
    execute "DROP SCHEMA geonames CASCADE"
    execute "DROP EXTENSION earthdistance"
    execute "DROP EXTENSION cube"
  end
end
