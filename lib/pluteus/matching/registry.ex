defmodule Pluteus.Matching.Registry do
  @moduledoc """
  spec-05 §15's registries: the external identifier schemes, the corpora the deployment
  holds, and the order of evidence rank it applies.

  **This is the one list of external identifier schemes.** A nomen carrying an identifier
  is written in one of these, and `Pluteus.Surfaces.Registry.nomen_schemes/0` reads them
  from here rather than keeping a list of its own, so a scheme cannot be known to one and
  not the other.

  A scheme names the level it identifies (§4.1), because a match at one level licenses
  conclusions about the levels above it and none about those below (§4.3), and a scheme
  without a level would be an identifier nobody could act on.
  """

  alias Pluteus.Registry

  @source "matching"

  @doc """
  Every external identifier scheme the registry names.
  """
  @spec schemes() :: [String.t()]
  def schemes, do: "schemes" |> section() |> Map.delete("for") |> Map.keys() |> Enum.sort()

  @doc """
  A scheme's name, where the registry holds it, so a writer names a scheme the registry
  vouches for. One it does not hold raises, rather than writing an identifier in a scheme
  nothing can act on.
  """
  @spec scheme!(String.t()) :: String.t()
  def scheme!(name) do
    _entry = scheme(name)
    name
  end

  @doc """
  The entity level a scheme identifies (§4.1).
  """
  @spec level(String.t()) :: String.t()
  def level(scheme), do: scheme |> scheme() |> Map.fetch!("level")

  @doc """
  Who issues a scheme identifying an agent, by the name a person knows them by. A scheme
  that names no issuer raises.
  """
  @spec issuer!(String.t()) :: String.t()
  def issuer!(scheme), do: scheme |> scheme() |> Map.fetch!("issued_by")

  @doc """
  Whether one res may carry several identifiers of a scheme at one level (§5.4).
  """
  @spec several?(String.t()) :: boolean()
  def several?(scheme), do: scheme |> scheme() |> Map.fetch!("several")

  @doc """
  The check-digit algorithm a scheme's identifiers carry (§4.4), or nil where it has none.
  """
  @spec check(String.t()) :: String.t() | nil
  def check(scheme), do: scheme |> scheme() |> Map.get("check")

  @doc """
  The form a scheme's identifiers take (§4.4), where the phase that reads the scheme has
  recorded it. A scheme no phase reads yet has none, and asking raises.
  """
  @spec syntax!(String.t()) :: :uuid | :isrc | :discid | :tconst
  def syntax!(scheme) do
    case scheme |> scheme() |> Map.fetch!("syntax") do
      "uuid" -> :uuid
      "isrc" -> :isrc
      "discid" -> :discid
      "tconst" -> :tconst
    end
  end

  @doc """
  The level an identifier of a scheme is at, where the scheme's level depends on what its
  publisher says the identified thing is: an IMDb title's type says whether it is a
  series or a work (§4.1). A type the registry does not name raises, since it is one the
  publisher added after the registry was written and nothing here knows what it is.
  """
  @spec level_of_type(String.t(), String.t()) :: String.t()
  def level_of_type(scheme, type),
    do: scheme |> scheme() |> Map.fetch!("levels_by_title_type") |> Map.fetch!(type)

  @doc """
  The levels a scheme may identify.
  """
  @spec levels() :: [String.t()]
  def levels, do: "levels" |> section() |> Map.fetch!("known")

  @doc """
  Every corpus the deployment holds.
  """
  @spec corpora() :: [String.t()]
  def corpora, do: "corpora" |> section() |> Map.delete("for") |> Map.keys() |> Enum.sort()

  @doc """
  The name a corpus's publisher gives it, which is the name its collective agent is
  known by (§3.1). A corpus whose entry gives none has not yet supplied anything to name.
  """
  @spec name!(String.t()) :: String.t()
  def name!(corpus), do: corpus |> corpus() |> Map.fetch!("name")

  @doc """
  How a corpus is credited where its terms oblige it (§6.4): what the household uses it
  for, a link to its publisher, its licence with a link to the licence, and the statement
  its publisher requires shown word for word, where its terms require one and nil where
  they do not.
  """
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

  @doc """
  The schemes a corpus answers.
  """
  @spec answers(String.t()) :: [String.t()]
  def answers(corpus), do: corpus |> corpus() |> Map.fetch!("answers")

  @doc """
  How a corpus reaches the household (§5.7): fetched, replicated or dropped.
  """
  @spec acquisition(String.t()) :: :fetched | :replicated | :dropped
  def acquisition(corpus) do
    case corpus |> corpus() |> Map.fetch!("acquisition") do
      "fetched" -> :fetched
      "replicated" -> :replicated
      "dropped" -> :dropped
    end
  end

  @doc """
  Whether a corpus's snapshot can advance (§5.6).
  """
  @spec advances?(String.t()) :: boolean()
  def advances?(corpus), do: corpus |> corpus() |> Map.fetch!("advances")

  @doc """
  The terms a corpus's data is published under, as the registry states them.
  """
  @spec terms(String.t()) :: String.t()
  def terms(corpus), do: corpus |> corpus() |> Map.fetch!("terms")

  @doc """
  Where a fetched corpus's files are, which files they are, how each is verified, and what
  states the snapshot's date (§5.7, §15).

  A file is verified by its size against the length announced for it, by its SHA-256
  against the publisher's checksum file, by its SHA-1 against the file list the Internet
  Archive keeps for an item, or by the entity tag Amazon S3 announces for it, computed in
  parts of the size given. The date is the last-modified time the files agree on, the
  name of the directory a pointer file names, where the publisher keeps each snapshot in
  a directory of its own, the file a fixed address redirects to, where the publisher
  names each snapshot's files for its date, or the date a response header states, which
  the files agree on.

  A file named for its snapshot's date writes `{stated_on}` where the date goes, and
  `named/2` gives the name a snapshot's file has.

  A corpus whose entry gives none of this is not yet acquirable, and asking raises rather
  than guessing at an address.
  """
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

  @doc """
  Where a holding carries each identifier a corpus answers: the tag keys per scheme, the
  ID3 frames an MP3 carries them in, and what a file must be for a disc ID to be computed
  from its cue sheet.
  """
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

  @doc """
  Where a book carries an ISBN a corpus answers (§9.3): the formats whose holdings are
  read for a package document, the names of the metadata companions read as one, and the
  four ways a package says an identifier is one — the scheme an attribute names, the type
  a refinement gives as a code list's value, a prefix on the value, and the prefixes a
  value naming no scheme begins with to claim it.
  """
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

  @doc """
  Where a holding states a title a corpus answers through the match file a media manager
  writes at the top of a show (§9.2): the match file's field naming the series.
  """
  @spec match_file_keys!(String.t()) :: %{series: String.t()}
  def match_file_keys!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("keys")
    %{series: Map.fetch!(entry, "match_file_series")}
  end

  @doc """
  What is held of a corpus published as a database dump: the schema sequence the held
  tables are written for, and the tables, in the order they are loaded.
  """
  @spec dump!(String.t()) :: %{schema_sequence: pos_integer(), tables: [String.t()]}
  def dump!(corpus) do
    entry = corpus |> corpus() |> Map.fetch!("dump")

    %{
      schema_sequence: Map.fetch!(entry, "schema_sequence"),
      tables: Map.fetch!(entry, "tables")
    }
  end

  @doc """
  How a gazetteer's answer to a coordinate is recorded at the granularity the evidence
  supports (§9.7): the feature codes that may answer, the stated accuracy a locality needs,
  how near it must be, how many neighbours must agree on a region, and how near anything
  must be to say anything at all.
  """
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

  @doc """
  The name a snapshot's file has: the registry's name, with the snapshot's date where the
  name writes `{stated_on}`. A name with no such place is the same for every snapshot.
  """
  @spec named(String.t(), Date.t()) :: String.t()
  def named(file, %Date{} = stated_on),
    do: String.replace(file, @stated_on, Date.to_iso8601(stated_on))

  @doc """
  The date a file's name states, read against the registry's name for it: `{:ok, date}`
  where the name is the registry's with an ISO 8601 date in place of `{stated_on}`, and
  `:error` where it is not, or where the registry's name has no place for a date.
  """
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

  @doc """
  The order of evidence rank the deployment applies (§5.3).
  """
  @spec rank_order() :: [String.t()]
  def rank_order, do: "rank_order" |> section() |> Map.fetch!("order")

  defp scheme(scheme), do: "schemes" |> section() |> Map.fetch!(scheme)
  defp corpus(corpus), do: "corpora" |> section() |> Map.fetch!(corpus)

  defp section(key), do: @source |> Registry.read() |> Map.fetch!(key)
end
