defmodule Pluteus.Corpus.Acquire do
  @moduledoc """
  Fetches a snapshot of a fetched corpus and verifies it before anything reads it
  (spec-05 §5.7), leaving the verified files for the corpus's importer.

  **The snapshot is dated before anything is fetched.** The publisher is asked what it
  announces for every file of the snapshot — a length and a last-modified time — and the
  date is the one the registry says states it: the time those files agree on, the name of
  the directory the publisher's pointer file names, the name of the file a fixed address
  redirects to, or the date a header of the publisher's own states, which the files
  agree on. Files whose dates disagree are two snapshots, or one being regenerated
  mid-fetch, and nothing is fetched until they agree.

  **Each file is held to what was announced.** Where the publisher publishes checksums —
  a checksum file beside the archives, or the file list the Internet Archive keeps for an
  item — they are read before anything is fetched and each file's digest is compared with
  its own. Where the file is served from Amazon S3, the entity tag announced for it is the
  digest, computed from what arrived in the parts the registry says it was uploaded in; a
  tag stating a number of parts other than that size gives the file stops the snapshot
  before anything is fetched, since what arrived could never agree with it. Where the
  registry says the publisher states nothing, the size announced is the only check there
  is. A file that disagrees refuses the snapshot, which records a finding and leaves the
  snapshot in use in use.

  **Each file's address is fixed when the snapshot begins**, and travels with what was
  announced for it, so a file fetched over several jobs is fetched from one place even
  after the publisher's pointer has moved on to a newer snapshot.

  A file already fetched whole is not fetched again, so a snapshot interrupted after its
  largest file resumes at the next one.
  """

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Fetch
  alias Pluteus.Corpus.Repo, as: CorpusRepo
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Ingest.Finding
  alias Pluteus.Matching.Registry
  alias Pluteus.Repo
  alias Pluteus.Xml

  @doc """
  Whether a corpus is due a new snapshot: none has been imported, or the one in use is as
  old as its registry entry allows, and no finding against the corpus is open.

  Answered from what the household holds, so a corpus that is not due costs the publisher
  no request at all.
  """
  @spec due?(String.t(), Date.t()) :: boolean()
  def due?(corpus, today \\ Date.utc_today()) do
    %{every_months: months} = Registry.fetch!(corpus)

    old_enough =
      case Corpus.current(corpus) do
        nil ->
          true

        %Snapshot{stated_on: stated_on} ->
          Date.compare(Date.shift(stated_on, month: months), today) != :gt
      end

    old_enough and not held_back?(corpus)
  end

  # spec-05 §12: due work excludes anything carrying a recorded failure until a person
  # clears it.
  defp held_back?(corpus) do
    Repo.exists?(from f in Finding, where: f.corpus == ^corpus and is_nil(f.cleared_at))
  end

  @typedoc """
  What a file of a snapshot is fetched against: where it is, the length and time its
  publisher announced, and the digests its publisher states, keyed by the algorithm's
  name (`"sha256"`, `"sha1"`, `"etag"`), which are none where it states none.
  """
  @type said :: %{
          url: String.t(),
          length: non_neg_integer(),
          last_modified: DateTime.t(),
          digests: %{String.t() => String.t()}
        }

  @typedoc "Each file of a snapshot, and what its publisher announced for it."
  @type announcement :: [{String.t(), said()}]

  @doc """
  Asks the publisher what it announces for every file of a corpus, and begins the
  snapshot those files are dated to.

  Answers the snapshot — new, part fetched, or already verified, imported or refused —
  with the announcement its files are fetched against. Files dated differently, a pointer
  or a header that names no date, a redirect to anything but one of the snapshot's files,
  a checksum file that names no line for one of them, an entity tag stating a number of
  parts its file's length does not divide into, or a question the publisher did not
  answer, stop here and nothing is begun.

  Options:

    * `:from` — the address the files, or the publisher's pointer file, are under, where
      it is not the registry's.
    * `:redirect` — the fixed address that redirects to the newest snapshot's file, where
      it is not the registry's.
  """
  @spec begin(String.t(), keyword()) ::
          {:ok, Snapshot.t(), announcement()}
          | {:error, {:dates_disagree, %{String.t() => Date.t()}}}
          | {:error, {:pointer_names_no_date, String.t()}}
          | {:error, {:header_names_no_date, %{String.t() => String.t()}}}
          | {:error, {:redirects_to_no_snapshot, String.t()}}
          | {:error, {:no_checksum, String.t()}}
          | {:error, {:parts_disagree, map()}}
          | {:error, {String.t(), term()}}
  def begin(corpus, options \\ []) do
    %{files: files, verified_by: verified_by, stated_by: stated_by} = Registry.fetch!(corpus)

    stated_by =
      case {stated_by, Keyword.fetch(options, :redirect)} do
        {{:redirect, _latest}, {:ok, latest}} -> {:redirect, latest}
        {stated_by, :error} -> stated_by
      end

    with {:ok, under, pointed} <- located(address(corpus, options), stated_by, files),
         files = Enum.map(files, &named(&1, pointed)),
         {:ok, digests} <- checksums(under, verified_by, files, pointed),
         {:ok, announced} <- announce(under, files, digests, asked(stated_by, verified_by)),
         {:ok, announced} <- tagged(announced, verified_by),
         {:ok, stated_on} <- dated(stated_by, pointed, announced) do
      said = Enum.map(announced, fn {file, said} -> {file, Map.delete(said, :headers)} end)
      {:ok, Corpus.begin(corpus, stated_on), said}
    end
  end

  # The headers of the publisher's own that date or verify a file, read with the rest of
  # what it announces. Once they have, the date is the snapshot's and the tag is a digest.
  defp asked(stated_by, verified_by), do: dating(stated_by) ++ verifying(verified_by)

  defp dating({:header, name}), do: [name]
  defp dating(_dated_otherwise), do: []

  defp verifying({:etag, _part_size}), do: ["etag"]
  defp verifying(_verified_otherwise), do: []

  # An entity tag is the digest its file is held to. One stating a number of parts the
  # file's length does not make at the registry's part size could never agree with what
  # arrives, which says the part size is not the one the publisher uploads in.
  defp tagged(announced, {:etag, part_size}) do
    Enum.reduce_while(announced, {:ok, []}, fn {file, said}, {:ok, tagged} ->
      tag = said.headers["etag"] |> String.trim("\"") |> String.downcase()

      case parts(tag) do
        stated when stated in [nil, div(said.length + part_size - 1, part_size)] ->
          {:cont, {:ok, tagged ++ [{file, %{said | digests: %{"etag" => tag}}}]}}

        stated ->
          detail = %{"file" => file, "etag" => tag, "length" => said.length, "parts" => stated}
          {:halt, {:error, {:parts_disagree, detail}}}
      end
    end)
  end

  defp tagged(announced, _verified_otherwise), do: {:ok, announced}

  # The number of parts a tag states, or nil where it is an upload in one part.
  defp parts(tag) do
    case String.split(tag, "-") do
      [_digest] -> nil
      [_digest, parts] -> String.to_integer(parts)
    end
  end

  @doc """
  The files of a snapshot still to fetch: announced, and not yet recorded on it.
  """
  @spec outstanding(Snapshot.t(), announcement()) :: announcement()
  def outstanding(%Snapshot{files: files}, announced),
    do: Enum.reject(announced, fn {file, _said} -> Map.has_key?(files, file) end)

  @doc """
  Fetches one file of a snapshot being fetched, and records it on the snapshot once it is
  whole and agrees with what its publisher stated.

  Answers `{:verified, snapshot}` where it was the last file the snapshot lacked,
  `{:fetched, snapshot}` where others remain, `:paused` where the deadline came first
  and what arrived is kept to resume from, the snapshot refused where the file is not the
  size announced or not the digest stated, or why the fetch stopped. A snapshot no longer
  being fetched — refused meanwhile, or already verified — is answered as it is, and
  nothing is fetched.

  Options:

    * `:until` — the deadline `Pluteus.Corpus.Fetch.file/3` stops at.
  """
  @spec fetch_file(Snapshot.t(), String.t(), said(), keyword()) ::
          {:verified | :fetched, Snapshot.t()}
          | :paused
          | {:refused, Snapshot.t()}
          | {:not_fetching, Snapshot.t()}
          | {:error, Fetch.stopped()}
  def fetch_file(%Snapshot{} = snapshot, file, said, options \\ []) do
    snapshot = CorpusRepo.reload!(snapshot)
    directory = Corpus.snapshot_directory(snapshot.corpus, snapshot.stated_on)

    verified_by = Registry.fetch!(snapshot.corpus).verified_by

    case snapshot.state do
      :fetching ->
        case arrived(said, Path.join(directory, file), options[:until], verified_by) do
          {:ok, arrived} -> held_to(snapshot, file, said, arrived, verified_by)
          {:paused, _held} -> :paused
          {:error, _stopped} = stopped -> stopped
        end

      _not_fetching ->
        {:not_fetching, snapshot}
    end
  end

  defp held_to(snapshot, file, %{length: length} = said, %{size: size} = arrived, verified_by) do
    cond do
      size != length ->
        detail = %{"file" => file, "announced" => length, "fetched" => size}
        {:refused, Corpus.refused(snapshot, "size_disagrees", detail)}

      disagreeing = disagreeing(said.digests, arrived.digests, verified_by) ->
        {algorithm, stated, fetched} = disagreeing

        detail = %{
          "file" => file,
          "algorithm" => algorithm,
          "stated" => stated,
          "fetched" => fetched
        }

        {:refused, Corpus.refused(snapshot, "digest_disagrees", detail)}

      true ->
        record(snapshot, file, said)
    end
  end

  defp disagreeing(stated, arrived, verified_by) do
    Enum.find_value(stated, fn {algorithm, digest} ->
      case Map.fetch!(arrived, digest_algorithm(algorithm, digest, verified_by)) do
        ^digest -> nil
        fetched -> {algorithm, digest, fetched}
      end
    end)
  end

  # The algorithm a publisher names, as `Pluteus.Corpus.Fetch` names it. An entity tag
  # stating no number of parts is an upload in one part, and is the whole file's MD5.
  defp digest_algorithm("sha256", _digest, _verified_by), do: :sha256
  defp digest_algorithm("sha1", _digest, _verified_by), do: :sha

  defp digest_algorithm("etag", tag, {:etag, part_size}),
    do: if(parts(tag), do: {:etag, part_size}, else: :md5)

  @doc """
  Fetches every outstanding file of the snapshot a corpus's publisher announces, one after
  another and with no deadline, and verifies it: `begin/2` and `fetch_file/4` in turn, for
  a fetch that is not run as scheduled jobs.
  """
  @spec fetch(String.t(), keyword()) ::
          {:ok, Snapshot.t()}
          | {:refused, Snapshot.t()}
          | {:error, term()}
  def fetch(corpus, options \\ []) do
    with {:ok, snapshot, announced} <- begin(corpus, options) do
      fetch_all(snapshot, outstanding(snapshot, announced), options)
    end
  end

  defp fetch_all(%Snapshot{state: :refused} = snapshot, _outstanding, _options),
    do: {:refused, snapshot}

  defp fetch_all(%Snapshot{state: :fetching} = snapshot, [], _options),
    do: {:ok, CorpusRepo.reload!(snapshot)}

  defp fetch_all(%Snapshot{state: :fetching} = snapshot, [{file, said} | rest], options) do
    case fetch_file(snapshot, file, said, options) do
      {:fetched, snapshot} -> fetch_all(snapshot, rest, options)
      {:verified, snapshot} -> {:ok, snapshot}
      {:refused, snapshot} -> {:refused, snapshot}
      {:error, stopped} -> {:error, {file, stopped}}
    end
  end

  defp fetch_all(%Snapshot{} = snapshot, _outstanding, _options), do: {:ok, snapshot}

  defp address(corpus, options),
    do: Keyword.get_lazy(options, :from, fn -> Registry.fetch!(corpus).from end)

  # Where the snapshot's files are: under the address itself, under the directory the
  # publisher's pointer file names there, or in the directory of the file the publisher's
  # fixed address redirects to; along with the date the name states. A name stating none
  # is no snapshot, and nothing under it is asked for.
  defp located(from, :last_modified, _files), do: {:ok, from, nil}
  defp located(from, {:header, _name}, _files), do: {:ok, from, nil}

  defp located(from, {:redirect, latest}, files) do
    case Fetch.location(latest, user_agent: Corpus.user_agent()) do
      {:ok, location} -> redirected(from, location, files)
      {:error, stopped} -> {:error, {latest, stopped}}
    end
  end

  defp located(from, {:pointer, pointer}, _files) do
    case Fetch.text(from <> pointer, user_agent: Corpus.user_agent()) do
      {:ok, body} ->
        directory = String.trim(body)

        with {:ok, stated_on} <- named_date(directory) do
          {:ok, from <> directory <> "/", stated_on}
        end

      {:error, stopped} ->
        {:error, {pointer, stopped}}
    end
  end

  # A directory named for the time the export began, `YYYYMMDD-HHMMSS`.
  defp named_date(directory) do
    with <<year::binary-4, month::binary-2, day::binary-2, "-", _time::binary-6>> <- directory,
         {:ok, stated_on} <- Date.from_iso8601("#{year}-#{month}-#{day}") do
      {:ok, stated_on}
    else
      _no_date -> {:error, {:pointer_names_no_date, directory}}
    end
  end

  # The redirect names one of the snapshot's files, under the registry's address, in a
  # directory of the snapshot's own; the file's name is the date. A redirect anywhere else
  # is not to this corpus's snapshot.
  defp redirected(from, location, files) do
    with true <- String.starts_with?(location, from),
         within = String.replace_prefix(location, from, ""),
         directory when directory != "." <- Path.dirname(within),
         {:ok, stated_on} <- dated_by_name(files, Path.basename(within)) do
      {:ok, from <> directory <> "/", stated_on}
    else
      _elsewhere -> {:error, {:redirects_to_no_snapshot, location}}
    end
  end

  defp dated_by_name(files, name) do
    Enum.find_value(files, :error, fn file ->
      case Registry.stated_on(file, name) do
        {:ok, stated_on} -> {:ok, stated_on}
        :error -> nil
      end
    end)
  end

  # A snapshot's name for a registry file, where the snapshot is dated before its files
  # are announced; one dated by its files' own times names each as the registry does.
  defp named(file, nil), do: file
  defp named(file, %Date{} = stated_on), do: Registry.named(file, stated_on)

  # The digests the publisher states for each file, keyed by algorithm: read from its
  # checksum file, one `<digest> *<file>` or `<digest>  <file>` line per file, or from the
  # `<sha1>` of each `<file>` in an item's file list. An entity tag is announced with the
  # file, and is read with it.
  defp checksums(_under, :size, _files, _stated_on), do: {:ok, %{}}
  defp checksums(_under, {:etag, _part_size}, _files, _stated_on), do: {:ok, %{}}

  defp checksums(under, {:sha256, checksums}, files, stated_on) do
    checksums = named(checksums, stated_on)

    with {:ok, body} <- checksum_file(under <> checksums, checksums) do
      body
      |> String.split("\n", trim: true)
      |> Map.new(fn line ->
        [digest, named] = String.split(line, ~r/\s+/, parts: 2)
        {String.trim_leading(named, "*"), String.downcase(digest)}
      end)
      |> stated_for(files, "sha256")
    end
  end

  defp checksums(under, {:files_xml, list}, files, stated_on) do
    list = named(list, stated_on)

    with {:ok, body} <- checksum_file(under <> list, list),
         {:ok, stated} <- listed(body, list) do
      stated_for(stated, files, "sha1")
    end
  end

  defp stated_for(stated, files, algorithm) do
    case Enum.reject(files, &Map.has_key?(stated, &1)) do
      [] -> {:ok, Map.new(files, &{&1, %{algorithm => Map.fetch!(stated, &1)}})}
      [unstated | _rest] -> {:error, {:no_checksum, unstated}}
    end
  end

  defp listed(body, list) do
    case Xml.read(body, &listing/3, %{file: nil, text: nil, sha1: %{}}) do
      {:ok, %{sha1: sha1}} -> {:ok, sha1}
      {:error, refusal} -> {:error, {list, refusal}}
    end
  end

  # The list's other elements — sizes, MD5s, formats — are not what a file is held to.
  defp listing({:startElement, _uri, ~c"file", _qname, attributes}, _location, state) do
    named = for {_uri, _prefix, ~c"name", value} <- attributes, do: to_string(value)
    %{state | file: List.first(named)}
  end

  defp listing({:startElement, _uri, ~c"sha1", _qname, _attributes}, _location, state),
    do: %{state | text: []}

  defp listing({:characters, characters}, _location, %{text: text} = state) when is_list(text),
    do: %{state | text: [text, to_string(characters)]}

  defp listing({:endElement, _uri, ~c"sha1", _qname}, _location, %{file: file} = state) do
    digest = state.text |> IO.iodata_to_binary() |> String.trim() |> String.downcase()
    %{state | text: nil, sha1: Map.put(state.sha1, file, digest)}
  end

  defp listing({:endElement, _uri, ~c"file", _qname}, _location, state),
    do: %{state | file: nil}

  defp listing(_event, _location, state), do: state

  defp checksum_file(url, name) do
    case Fetch.text(url, user_agent: Corpus.user_agent()) do
      {:ok, body} -> {:ok, body}
      {:error, stopped} -> {:error, {name, stopped}}
    end
  end

  defp announce(under, files, digests, asked) do
    Enum.reduce_while(files, {:ok, []}, fn file, {:ok, announced} ->
      url = under <> file

      case Fetch.head(url, user_agent: Corpus.user_agent(), headers: asked) do
        {:ok, said} ->
          said = Map.merge(said, %{url: url, digests: Map.get(digests, file, %{})})
          {:cont, {:ok, [{file, said} | announced]}}

        {:error, stopped} ->
          {:halt, {:error, {file, stopped}}}
      end
    end)
    |> case do
      {:ok, announced} -> {:ok, Enum.reverse(announced)}
      stopped -> stopped
    end
  end

  defp dated(:last_modified, nil, announced) do
    dates =
      Map.new(announced, fn {file, said} -> {file, DateTime.to_date(said.last_modified)} end)

    case dates |> Map.values() |> Enum.uniq() do
      [stated_on] -> {:ok, stated_on}
      _several -> {:error, {:dates_disagree, dates}}
    end
  end

  defp dated({:pointer, _pointer}, %Date{} = stated_on, _announced), do: {:ok, stated_on}
  defp dated({:redirect, _latest}, %Date{} = stated_on, _announced), do: {:ok, stated_on}

  defp dated({:header, name}, nil, announced) do
    stated = Map.new(announced, fn {file, said} -> {file, Map.fetch!(said.headers, name)} end)

    case stated |> Map.values() |> Enum.uniq() |> Enum.map(&Date.from_iso8601/1) do
      [{:ok, stated_on}] -> {:ok, stated_on}
      [{:error, _not_a_date}] -> {:error, {:header_names_no_date, stated}}
      _several -> {:error, {:dates_disagree, stated}}
    end
  end

  # What is held of a file: one already whole at its destination is what arrived, and is
  # digested by each algorithm the publisher states a digest in; otherwise it is fetched,
  # resuming any partial download.
  defp arrived(said, destination, deadline, verified_by) do
    algorithms =
      Enum.map(said.digests, fn {name, digest} ->
        digest_algorithm(name, digest, verified_by)
      end)

    case File.stat(destination) do
      {:ok, %File.Stat{size: size}} ->
        {:ok, %{size: size, digests: Map.new(algorithms, &{&1, Fetch.digest(destination, &1)})}}

      {:error, :enoent} ->
        Fetch.file(said.url, destination,
          user_agent: Corpus.user_agent(),
          until: deadline,
          digests: algorithms
        )
    end
  end

  # The snapshot is read again under a lock, so that two files finishing at once cannot
  # each record itself over the other; the last one the registry names verifies it.
  defp record(snapshot, file, said) do
    {:ok, recorded} =
      CorpusRepo.transaction(fn ->
        held =
          CorpusRepo.one!(from s in Snapshot, where: s.id == ^snapshot.id, lock: "FOR UPDATE")

        files = Map.put(held.files, file, recorded(said))

        named = Enum.map(Registry.fetch!(held.corpus).files, &named(&1, held.stated_on))

        if Enum.all?(named, &Map.has_key?(files, &1)) do
          {:verified, Corpus.verified(held, files)}
        else
          {:fetched, Corpus.fetched(held, files)}
        end
      end)

    recorded
  end

  # Each digest the file agreed with is recorded under its algorithm's name.
  defp recorded(said) do
    Map.merge(said.digests, %{
      "url" => said.url,
      "size" => said.length,
      "last_modified" => DateTime.to_iso8601(said.last_modified)
    })
  end
end
