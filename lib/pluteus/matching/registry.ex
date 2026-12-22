defmodule Pluteus.Matching.Registry do
  @moduledoc "The matching registry: identifier schemes, corpora, levels and evidence rank."

  alias Pluteus.Registry

  @source "matching"

  @doc "Every external identifier scheme the registry names."
  @spec schemes() :: [String.t()]
  def schemes, do: "schemes" |> section() |> Map.delete("for") |> Map.keys() |> Enum.sort()

  @doc "A scheme's name, where the registry holds it."
  @spec scheme!(String.t()) :: String.t()
  def scheme!(name) do
    _entry = scheme(name)
    name
  end

  @doc "The entity level a scheme identifies."
  @spec level(String.t()) :: String.t()
  def level(scheme), do: scheme |> scheme() |> Map.fetch!("level")

  @doc "Who issues a scheme identifying an agent, by the name a person knows them by."
  @spec issuer!(String.t()) :: String.t()
  def issuer!(scheme), do: scheme |> scheme() |> Map.fetch!("issued_by")

  @doc "Whether one res may carry several identifiers of a scheme at one level."
  @spec several?(String.t()) :: boolean()
  def several?(scheme), do: scheme |> scheme() |> Map.fetch!("several")

  @doc "The check-digit algorithm a scheme's identifiers carry, or nil."
  @spec check(String.t()) :: String.t() | nil
  def check(scheme), do: scheme |> scheme() |> Map.get("check")

  @doc "The form a scheme's identifiers take."
  @spec syntax!(String.t()) :: :uuid | :isrc | :discid | :tconst
  def syntax!(scheme) do
    case scheme |> scheme() |> Map.fetch!("syntax") do
      "uuid" -> :uuid
      "isrc" -> :isrc
      "discid" -> :discid
      "tconst" -> :tconst
    end
  end

  @doc "The level an identifier of a scheme is at, given the type its publisher states."
  @spec level_of_type(String.t(), String.t()) :: String.t()
  def level_of_type(scheme, type),
    do: scheme |> scheme() |> Map.fetch!("levels_by_title_type") |> Map.fetch!(type)

  @doc "The levels a scheme may identify."
  @spec levels() :: [String.t()]
  def levels, do: "levels" |> section() |> Map.fetch!("known")

  @doc "Every corpus the deployment holds."
  @spec corpora() :: [String.t()]
  def corpora, do: "corpora" |> section() |> Map.delete("for") |> Map.keys() |> Enum.sort()

  @doc "The name a corpus's publisher gives it."
  @spec name!(String.t()) :: String.t()
  def name!(corpus), do: corpus |> corpus() |> Map.fetch!("name")

  @doc "How a corpus is credited where its terms oblige it."
  @spec attribution!(String.t()) :: %{
          what: String.t(),
          link: String.t(),
          licence: String.t(),
          licence_link: String.t(),
          statement: String.t() | nil
        }
  def attribution!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("attribution")

    %{
      what: Map.fetch!(entry, "what"),
      link: Map.fetch!(entry, "link"),
      licence: Map.fetch!(entry, "licence"),
      licence_link: Map.fetch!(entry, "licence_link"),
      statement: Map.get(entry, "statement")
    }
  end

  @doc "The schemes a corpus answers."
  @spec answers(String.t()) :: [String.t()]
  def answers(corpus), do: corpus |> corpus() |> Map.fetch!("answers")

  @doc "How a corpus reaches the household: fetched, replicated or dropped."
  @spec acquisition(String.t()) :: :fetched | :replicated | :dropped
  def acquisition(corpus) do
    case corpus |> corpus() |> Map.fetch!("acquisition") do
      "fetched" -> :fetched
      "replicated" -> :replicated
      "dropped" -> :dropped
    end
  end

  @doc "Whether a corpus's snapshot can advance."
  @spec advances?(String.t()) :: boolean()
  def advances?(corpus), do: corpus |> corpus() |> Map.fetch!("advances")

  @doc "The terms a corpus's data is published under."
  @spec terms(String.t()) :: String.t()
  def terms(corpus), do: corpus |> corpus() |> Map.fetch!("terms")

  @doc "Where a fetched corpus's files are, how each is verified, and what dates the snapshot."
  @spec fetch!(String.t()) :: %{
          from: String.t(),
          files: [String.t()],
          verified_by:
            :size | {:sha256, String.t()} | {:files_xml, String.t()} | {:etag, pos_integer()},
          stated_by:
            :last_modified
            | {:pointer, String.t()}
            | {:redirect, String.t()}
            | {:header, String.t()},
          every_months: pos_integer()
        }
  def fetch!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("fetch")

    %{
      from: Map.fetch!(entry, "from"),
      files: Map.fetch!(entry, "files"),
      verified_by: verified_by(Map.fetch!(entry, "verified_by"), entry),
      stated_by: stated_by(Map.fetch!(entry, "stated_by"), entry),
      every_months: Map.fetch!(entry, "every_months")
    }
  end

  @doc "Where a holding carries each identifier a corpus answers."
  @spec keys!(String.t()) :: %{
          tags: %{String.t() => [String.t()]},
          ufid_owner: String.t(),
          ufid_scheme: String.t(),
          id3_text: %{String.t() => String.t()},
          disc: %{sample_rate: pos_integer(), channels: pos_integer(), codecs: [String.t()]}
        }
  def keys!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("keys")
    id3 = Map.fetch!(entry, "id3")
    disc = Map.fetch!(entry, "disc")

    %{
      tags: Map.fetch!(entry, "tags"),
      ufid_owner: Map.fetch!(id3, "ufid_owner"),
      ufid_scheme: Map.fetch!(id3, "ufid_scheme"),
      id3_text: Map.fetch!(id3, "text"),
      disc: %{
        sample_rate: Map.fetch!(disc, "sample_rate"),
        channels: Map.fetch!(disc, "channels"),
        codecs: Map.fetch!(disc, "codecs")
      }
    }
  end

  @doc "Where a book carries an ISBN a corpus answers, in its package document."
  @spec package_keys!(String.t()) :: %{
          formats: [String.t()],
          companions: [String.t()],
          schemes: [String.t()],
          identifier_types: %{String.t() => [String.t()]},
          prefixes: [String.t()],
          bare_prefixes: [String.t()]
        }
  def package_keys!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("keys")

    %{
      formats: Map.fetch!(entry, "formats"),
      companions: Map.fetch!(entry, "companions"),
      schemes: Map.fetch!(entry, "schemes"),
      identifier_types: Map.fetch!(entry, "identifier_types"),
      prefixes: Map.fetch!(entry, "prefixes"),
      bare_prefixes: Map.fetch!(entry, "bare_prefixes")
    }
  end

  @doc "The field of a match file that names the series a title belongs to."
  @spec match_file_keys!(String.t()) :: %{series: String.t()}
  def match_file_keys!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("keys")
    %{series: Map.fetch!(entry, "match_file_series")}
  end

  @doc "The schema sequence and tables held for a corpus published as a database dump."
  @spec dump!(String.t()) :: %{schema_sequence: pos_integer(), tables: [String.t()]}
  def dump!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("dump")

    %{
      schema_sequence: Map.fetch!(entry, "schema_sequence"),
      tables: Map.fetch!(entry, "tables")
    }
  end

  @doc "How a gazetteer's answer to a coordinate is recorded at the granularity the evidence supports."
  @spec reverse_geocoding!(String.t()) :: %{
          answering_codes: [String.t()],
          locality_accuracy_metres: number(),
          locality_within_metres: number(),
          agreeing_places: pos_integer(),
          nearby_within_metres: number()
        }
  def reverse_geocoding!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("reverse_geocoding")

    %{
      answering_codes: Map.fetch!(entry, "answering_codes"),
      locality_accuracy_metres: Map.fetch!(entry, "locality_accuracy_metres"),
      locality_within_metres: Map.fetch!(entry, "locality_within_metres"),
      agreeing_places: Map.fetch!(entry, "agreeing_places"),
      nearby_within_metres: Map.fetch!(entry, "nearby_within_metres")
    }
  end

  defp verified_by("size", _entry), do: :size
  defp verified_by("sha256", entry), do: {:sha256, Map.fetch!(entry, "checksums")}
  defp verified_by("files_xml", entry), do: {:files_xml, Map.fetch!(entry, "checksums")}
  defp verified_by("etag", entry), do: {:etag, Map.fetch!(entry, "part_size")}

  defp stated_by("last_modified", _entry), do: :last_modified
  defp stated_by("pointer", entry), do: {:pointer, Map.fetch!(entry, "pointer")}
  defp stated_by("redirect", entry), do: {:redirect, Map.fetch!(entry, "redirect")}
  defp stated_by("header", entry), do: {:header, Map.fetch!(entry, "header")}

  @stated_on "{stated_on}"

  @doc "The name a snapshot's file has, with the snapshot's date in place of `{stated_on}`."
  @spec named(String.t(), Date.t()) :: String.t()
  def named(file, %Date{} = stated_on),
    do: String.replace(file, @stated_on, Date.to_iso8601(stated_on))

  @doc "The date a file's name states, read against the registry's name for it."
  @spec stated_on(String.t(), String.t()) :: {:ok, Date.t()} | :error
  def stated_on(file, name) do
    with [before, rest] <- String.split(file, @stated_on, parts: 2),
         between when between >= 0 <- byte_size(name) - byte_size(before) - byte_size(rest),
         true <- String.starts_with?(name, before) and String.ends_with?(name, rest),
         {:ok, stated_on} <- Date.from_iso8601(binary_part(name, byte_size(before), between)) do
      {:ok, stated_on}
    else
      _not_this_file -> :error
    end
  end

  @doc "The order of evidence rank the deployment applies."
  @spec rank_order() :: [String.t()]
  def rank_order, do: "rank_order" |> section() |> Map.fetch!("order")

  defp scheme(scheme), do: "schemes" |> section() |> Map.fetch!(scheme)
  defp corpus(corpus), do: "corpora" |> section() |> Map.fetch!(corpus)

  defp section(key), do: @source |> Registry.read() |> Map.fetch!(key)
end
