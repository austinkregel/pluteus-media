defmodule Pluteus.Corpus.Geonames do
  @moduledoc "Imports a verified GeoNames snapshot into the corpora's database."

  alias Ecto.Adapters.SQL
  alias Pluteus.Corpus
  alias Pluteus.Corpus.Repo
  alias Pluteus.Corpus.Snapshot

  @corpus "geonames"

  @tables [
    {"places", {:zipped, "allCountries.zip", "allCountries.txt"},
     ~w(geonameid name asciiname alternatenames latitude longitude feature_class feature_code
        country_code cc2 admin1_code admin2_code admin3_code admin4_code population elevation
        dem timezone modified_on)},
    {"admin1", {:plain, "admin1CodesASCII.txt"}, ~w(code name asciiname geonameid)},
    {"admin2", {:plain, "admin2Codes.txt"}, ~w(code name asciiname geonameid)},
    {"countries", {:commented, "countryInfo.txt"},
     ~w(iso iso3 iso_numeric fips name capital area_square_km population continent tld
        currency_code currency_name phone postal_code_format postal_code_regex languages
        geonameid neighbours equivalent_fips_code)}
  ]

  @doc "Imports a verified snapshot, making it the one lookups read."
  @spec import_snapshot(Snapshot.t()) :: Snapshot.t()
  def import_snapshot(%Snapshot{corpus: @corpus, state: :verified} = snapshot) do
    directory = Corpus.snapshot_directory(@corpus, snapshot.stated_on)

    {:ok, imported} =
      Repo.transaction(
        fn ->
          Repo.query!("CREATE SCHEMA geonames_incoming")

          for {table, source, columns} <- @tables do
            Repo.query!(
              "CREATE TABLE geonames_incoming.#{table} (LIKE geonames.#{table} INCLUDING ALL)"
            )

            load(table, columns, rows(directory, source))
          end

          Repo.query!("ALTER SCHEMA geonames RENAME TO geonames_previous")
          Repo.query!("ALTER SCHEMA geonames_incoming RENAME TO geonames")
          Repo.query!("DROP SCHEMA geonames_previous CASCADE")

          Corpus.imported(snapshot)
        end,
        timeout: :infinity
      )

    File.rm_rf!(directory)
    imported
  end

  defp rows(directory, {:zipped, archive, entry}) do
    {:ok, [extracted]} =
      :zip.extract(String.to_charlist(Path.join(directory, archive)),
        cwd: String.to_charlist(directory),
        file_list: [String.to_charlist(entry)]
      )

    extracted |> to_string() |> File.stream!(1_048_576)
  end

  defp rows(directory, {:plain, file}),
    do: directory |> Path.join(file) |> File.stream!(1_048_576)

  defp rows(directory, {:commented, file}) do
    directory
    |> Path.join(file)
    |> File.stream!(:line)
    |> Stream.reject(&String.starts_with?(&1, "#"))
  end

  defp load(table, columns, rows) do
    copy =
      SQL.stream(
        Repo,
        "COPY geonames_incoming.#{table} (#{Enum.join(columns, ", ")}) FROM STDIN " <>
          "WITH (FORMAT csv, DELIMITER E'\\t', QUOTE E'\\x01', NULL '')"
      )

    Enum.into(rows, copy)
  end
end
