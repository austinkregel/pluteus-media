defmodule Pluteus.Corpus.Acquire do
  @moduledoc "Fetches a corpus snapshot and verifies its files before anything reads them."

  import Ecto.Query, only: [from: 2]

  alias Pluteus.Corpus
  alias Pluteus.Corpus.Fetch
  alias Pluteus.Corpus.Repo, as: CorpusRepo
  alias Pluteus.Corpus.Snapshot
  alias Pluteus.Ingest.Finding
  alias Pluteus.Matching.Registry
  alias Pluteus.Repo
  alias Pluteus.Xml

  @doc "Whether a corpus is due a new snapshot."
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

  defp held_back?(corpus) do
    Repo.exists?(from f in Finding, where: f.corpus == ^corpus and is_nil(f.cleared_at))
  end

  @typedoc "What a file of a snapshot is fetched against."
  @type said :: %{
          url: String.t(),
          length: non_neg_integer(),
          last_modified: DateTime.t(),
          digests: %{String.t() => String.t()}
        }

  @typedoc "Each file of a snapshot, and what its publisher announced for it."
  @type announcement :: [{String.t(), said()}]

  @doc "Asks the publisher what it announces for each file of a corpus and begins the snapshot."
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

  defp asked(stated_by, verified_by), do: dating(stated_by) ++ verifying(verified_by)

  defp dating({:header, name}), do: [name]
  defp dating(_dated_otherwise), do: []

  defp verifying({:etag, _part_size}), do: ["etag"]
  defp verifying(_verified_otherwise), do: []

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

  defp parts(tag) do
    case String.split(tag, "-") do
      [_digest] -> nil
      [_digest, parts] -> String.to_integer(parts)
    end
  end

  @doc "The files of a snapshot still to fetch."
  @spec outstanding(Snapshot.t(), announcement()) :: announcement()
  def outstanding(%Snapshot{files: files}, announced),
    do: Enum.reject(announced, fn {file, _said} -> Map.has_key?(files, file) end)

  @doc "Fetches one file of a snapshot being fetched and records it on the snapshot."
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

  defp digest_algorithm("sha256", _digest, _verified_by), do: :sha256
  defp digest_algorithm("sha1", _digest, _verified_by), do: :sha

  defp digest_algorithm("etag", tag, {:etag, part_size}),
    do: if(parts(tag), do: {:etag, part_size}, else: :md5)

  @doc "Fetches and verifies every outstanding file of a corpus's snapshot, with no deadline."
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

  defp named_date(directory) do
    with <<year::binary-4, month::binary-2, day::binary-2, "-", _time::binary-6>> <- directory,
         {:ok, stated_on} <- Date.from_iso8601("#{year}-#{month}-#{day}") do
      {:ok, stated_on}
    else
      _no_date -> {:error, {:pointer_names_no_date, directory}}
    end
  end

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

  defp named(file, nil), do: file
  defp named(file, %Date{} = stated_on), do: Registry.named(file, stated_on)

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

  defp recorded(said) do
    Map.merge(said.digests, %{
      "url" => said.url,
      "size" => said.length,
      "last_modified" => DateTime.to_iso8601(said.last_modified)
    })
  end
end
