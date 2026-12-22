defmodule Pluteus.Corpus.Fetch do
  @moduledoc "Downloads one corpus file, resuming from a partial download where one is held."

  @timeout 60_000

  @redirects [301, 302, 303, 307, 308]

  @typedoc "A digest algorithm: a `:crypto` name, or `{:etag, part_size}` for an S3 entity tag."
  @type algorithm :: atom() | {:etag, pos_integer()}

  @typedoc "The size of what arrived, and a digest per algorithm asked for."
  @type arrived :: %{size: non_neg_integer(), digests: %{algorithm() => String.t()}}

  @typedoc "Why a fetch stopped."
  @type stopped ::
          {:status, pos_integer()}
          | {:range_not_honoured, String.t()}
          | {:short, expected: non_neg_integer(), got: non_neg_integer()}
          | :timeout
          | {:transport, term()}

  @doc "Fetches a URL to a destination, resuming a partial download where one is held."
  @spec file(String.t(), Path.t(), keyword()) ::
          {:ok, arrived()} | {:paused, non_neg_integer()} | {:error, stopped()}
  def file(url, destination, options) do
    user_agent = Keyword.fetch!(options, :user_agent)
    algorithms = Keyword.get(options, :digests, [])
    deadline = Keyword.get(options, :until)
    partial = destination <> ".partial"

    File.mkdir_p!(Path.dirname(destination))

    held = held(partial)
    headers = [{~c"user-agent", String.to_charlist(user_agent)} | range(held)]

    {:ok, request} =
      :httpc.request(
        :get,
        {String.to_charlist(url), headers},
        http_options(url),
        sync: false,
        stream: {:self, :once},
        body_format: :binary
      )

    with :ok <- receive_body(request, partial, held, deadline) do
      File.rename!(partial, destination)
      {:ok, %{size: File.stat!(destination).size, digests: digests(destination, algorithms)}}
    end
  end

  @typedoc "What the publisher announces for a file before it is fetched."
  @type announced :: %{
          length: non_neg_integer(),
          last_modified: DateTime.t(),
          headers: %{String.t() => String.t()}
        }

  @doc "Asks what the publisher announces for a URL, without fetching it."
  @spec head(String.t(), keyword()) ::
          {:ok, announced()}
          | {:error,
             {:status, pos_integer()} | {:not_announced, String.t()} | {:transport, term()}}
  def head(url, options) do
    user_agent = Keyword.fetch!(options, :user_agent)
    asked = Keyword.get(options, :headers, [])
    headers = [{~c"user-agent", String.to_charlist(user_agent)}]

    case :httpc.request(
           :head,
           {String.to_charlist(url), headers},
           [{:timeout, @timeout} | http_options(url)],
           []
         ) do
      {:ok, {{_version, 200, _reason}, headers, _body}} -> announced(headers, asked)
      {:ok, {{_version, status, _reason}, _headers, _body}} -> {:error, {:status, status}}
      {:error, reason} -> {:error, {:transport, reason}}
    end
  end

  @doc "The URL a redirect at a URL names, without following it."
  @spec location(String.t(), keyword()) ::
          {:ok, String.t()}
          | {:error,
             {:status, pos_integer()} | {:not_announced, String.t()} | {:transport, term()}}
  def location(url, options) do
    user_agent = Keyword.fetch!(options, :user_agent)
    headers = [{~c"user-agent", String.to_charlist(user_agent)}]
    http_options = Keyword.put(http_options(url), :autoredirect, false)

    case :httpc.request(
           :head,
           {String.to_charlist(url), headers},
           [{:timeout, @timeout} | http_options],
           []
         ) do
      {:ok, {{_version, status, _reason}, headers, _body}} when status in @redirects ->
        case header(headers, "location") do
          nil -> {:error, {:not_announced, "location"}}
          location -> {:ok, url |> URI.merge(location) |> URI.to_string()}
        end

      {:ok, {{_version, status, _reason}, _headers, _body}} ->
        {:error, {:status, status}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  @doc "The body of a small file at a URL."
  @spec text(String.t(), keyword()) ::
          {:ok, binary()} | {:error, {:status, pos_integer()} | {:transport, term()}}
  def text(url, options) do
    user_agent = Keyword.fetch!(options, :user_agent)
    headers = [{~c"user-agent", String.to_charlist(user_agent)}]

    case :httpc.request(
           :get,
           {String.to_charlist(url), headers},
           [{:timeout, @timeout} | http_options(url)],
           body_format: :binary
         ) do
      {:ok, {{_version, 200, _reason}, _headers, body}} -> {:ok, body}
      {:ok, {{_version, status, _reason}, _headers, _body}} -> {:error, {:status, status}}
      {:error, reason} -> {:error, {:transport, reason}}
    end
  end

  @doc "The digest of a whole file, as lowercase hexadecimal."
  @spec digest(Path.t(), algorithm()) :: String.t()
  def digest(path, algorithm), do: path |> digests([algorithm]) |> Map.fetch!(algorithm)

  defp announced(headers, asked) do
    with {:ok, length} <- announced_length(header(headers, "content-length")),
         {:ok, last_modified} <- announced_date(header(headers, "last-modified")),
         {:ok, further} <- announced_headers(headers, asked) do
      {:ok, %{length: length, last_modified: last_modified, headers: further}}
    end
  end

  defp announced_headers(headers, asked) do
    Enum.reduce_while(asked, {:ok, %{}}, fn name, {:ok, read} ->
      case header(headers, name) do
        nil -> {:halt, {:error, {:not_announced, name}}}
        value -> {:cont, {:ok, Map.put(read, name, value)}}
      end
    end)
  end

  defp announced_length(nil), do: {:error, {:not_announced, "content-length"}}
  defp announced_length(length), do: {:ok, String.to_integer(length)}

  defp announced_date(nil), do: {:error, {:not_announced, "last-modified"}}

  defp announced_date(http_date) do
    {{_y, _mo, _d}, {_h, _mi, _s}} =
      erl = :httpd_util.convert_request_date(String.to_charlist(http_date))

    {:ok, erl |> NaiveDateTime.from_erl!() |> DateTime.from_naive!("Etc/UTC")}
  end

  defp held(partial) do
    case File.stat(partial) do
      {:ok, %File.Stat{size: size}} -> size
      {:error, :enoent} -> 0
    end
  end

  defp range(0), do: []
  defp range(held), do: [{~c"range", String.to_charlist("bytes=#{held}-")}]

  defp receive_body(request, partial, held, deadline) do
    receive do
      {:http, {^request, :stream_start, headers, stream}} ->
        with {:ok, from, total} <- starting_at(headers, held) do
          write(request, stream, partial, {from, total}, deadline)
        end

      {:http, {^request, {{_version, 416, _reason}, headers, _body}}} ->
        already_whole(headers, held)

      {:http, {^request, {{_version, status, _reason}, _headers, _body}}} ->
        {:error, {:status, status}}

      {:http, {^request, {:error, reason}}} ->
        {:error, {:transport, reason}}
    after
      @timeout ->
        :httpc.cancel_request(request)
        {:error, :timeout}
    end
  end

  defp starting_at(headers, held) do
    case header(headers, "content-range") do
      nil ->
        {:ok, 0, whole_length(headers, 0)}

      range ->
        with [_all, from, total] <- Regex.run(~r/^bytes (\d+)-\d+\/(\d+)$/, range),
             ^held <- String.to_integer(from) do
          {:ok, held, String.to_integer(total)}
        else
          _elsewhere -> {:error, {:range_not_honoured, range}}
        end
    end
  end

  defp whole_length(headers, from) do
    case header(headers, "content-length") do
      nil -> nil
      length -> from + String.to_integer(length)
    end
  end

  defp already_whole(headers, held) do
    range = header(headers, "content-range")

    with "bytes */" <> total <- range,
         {^held, ""} <- Integer.parse(total) do
      :ok
    else
      _otherwise -> {:error, {:range_not_honoured, range || "416 with no Content-Range"}}
    end
  end

  defp write(request, stream, partial, {from, total}, deadline) do
    file = File.open!(partial, if(from == 0, do: [:write, :binary], else: [:append, :binary]))

    received =
      try do
        :ok = :httpc.stream_next(stream)
        chunks(request, stream, file, deadline)
      after
        File.close(file)
      end

    complete(received, partial, total)
  end

  defp chunks(request, stream, file, deadline) do
    receive do
      {:http, {^request, :stream, chunk}} ->
        :ok = IO.binwrite(file, chunk)

        if past?(deadline) do
          :httpc.cancel_request(request)
          flush(request)
          :paused
        else
          :ok = :httpc.stream_next(stream)
          chunks(request, stream, file, deadline)
        end

      {:http, {^request, :stream_end, _headers}} ->
        :ok

      {:http, {^request, {:error, reason}}} ->
        {:error, {:transport, reason}}
    after
      @timeout ->
        :httpc.cancel_request(request)
        {:error, :timeout}
    end
  end

  defp flush(request) do
    receive do
      {:http, {^request, _message}} -> flush(request)
      {:http, {^request, _message, _headers}} -> flush(request)
      {:http, {^request, _message, _headers, _stream}} -> flush(request)
    after
      0 -> :ok
    end
  end

  defp past?(nil), do: false
  defp past?(deadline), do: System.monotonic_time(:millisecond) >= deadline

  defp complete({:error, _} = stopped, _partial, _total), do: stopped
  defp complete(:paused, partial, _total), do: {:paused, File.stat!(partial).size}
  defp complete(:ok, _partial, nil), do: :ok

  defp complete(:ok, partial, total) do
    case File.stat!(partial).size do
      ^total -> :ok
      got -> {:error, {:short, expected: total, got: got}}
    end
  end

  defp header(headers, name) do
    case List.keyfind(headers, String.to_charlist(name), 0) do
      {_name, value} -> to_string(value)
      nil -> nil
    end
  end

  defp digests(path, algorithms) do
    states = Map.new(algorithms, &{&1, initial(&1)})

    path
    |> File.stream!(1_048_576)
    |> Enum.reduce(states, fn chunk, states ->
      Map.new(states, fn {algorithm, state} -> {algorithm, updated(state, chunk)} end)
    end)
    |> Map.new(fn {algorithm, state} -> {algorithm, final(state)} end)
  end

  defp initial({:etag, part_size}),
    do: {:etag, part_size, :crypto.hash_init(:md5), 0, []}

  defp initial(algorithm), do: {:hash, :crypto.hash_init(algorithm)}

  defp updated({:hash, state}, chunk), do: {:hash, :crypto.hash_update(state, chunk)}

  defp updated({:etag, part_size, part, filled, parts}, chunk) do
    room = part_size - filled

    if byte_size(chunk) < room do
      {:etag, part_size, :crypto.hash_update(part, chunk), filled + byte_size(chunk), parts}
    else
      ending = binary_part(chunk, 0, room)
      rest = binary_part(chunk, room, byte_size(chunk) - room)
      whole = part |> :crypto.hash_update(ending) |> :crypto.hash_final()
      updated({:etag, part_size, :crypto.hash_init(:md5), 0, [whole | parts]}, rest)
    end
  end

  defp final({:hash, state}), do: state |> :crypto.hash_final() |> Base.encode16(case: :lower)

  defp final({:etag, _part_size, part, filled, parts}) do
    parts = if filled > 0, do: [:crypto.hash_final(part) | parts], else: parts
    joined = :crypto.hash(:md5, parts |> Enum.reverse() |> IO.iodata_to_binary())

    Base.encode16(joined, case: :lower) <> "-" <> Integer.to_string(length(parts))
  end

  defp http_options("https" <> _rest) do
    [
      autoredirect: true,
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        depth: 4,
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]
  end

  defp http_options(_plain), do: [autoredirect: true]
end
