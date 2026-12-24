defmodule Pluteus.Publication do
  @moduledoc "An EPUB's text, in the order the publication reads in."

  alias Pluteus.Archive
  alias Pluteus.Storage
  alias Pluteus.Xml

  @signature "application/epub+zip"
  @name "mimetype"

  @head 1_024

  @container "META-INF/container.xml"

  @structure 2_000_000
  @content 16_000_000

  @typedoc "Why a publication could not be read."
  @type refusal :: {:no_entry, String.t()} | {:unreadable, String.t(), term()}

  @doc "Whether the bytes at a location are a publication of this kind."
  @spec publication?(String.t()) :: boolean()
  def publication?(location) do
    case Storage.leading(location, @head) do
      <<"PK", 3, 4, _fixed::binary-size(22), named::little-16, extra::little-16, head::binary>> ->
        says_so?(head, named, extra)

      _not_an_archive ->
        false
    end
  end

  defp says_so?(head, named, extra) do
    with <<name::binary-size(named), _extra::binary-size(extra), stated::binary>> <- head,
         @name <- name,
         true <- byte_size(stated) >= byte_size(@signature) do
      binary_slice(stated, 0, byte_size(@signature)) == @signature
    else
      _another_archive -> false
    end
  end

  @doc "The publication's documents, in reading order, as text."
  @spec divisions(String.t()) :: {:ok, [String.t()]} | {:error, refusal()}
  def divisions(location) do
    with {:ok, package} <- package(location),
         {:ok, entries} <- spine(location, package) do
      read_each(location, entries)
    end
  end

  @typedoc "One identifier a package document states, with its scheme and types."
  @type stated_identifier :: %{
          value: String.t(),
          scheme: String.t() | nil,
          types: [{String.t() | nil, String.t()}]
        }

  @doc "The identifiers the publication's package document states, in document order."
  @spec identifiers(String.t()) :: {:ok, [stated_identifier()]} | {:error, refusal()}
  def identifiers(location) do
    with {:ok, package} <- package(location),
         {:ok, bytes} <- entry(location, package, @structure) do
      stated(bytes, package)
    end
  end

  @doc "The identifiers a package document states when read on its own."
  @spec package_identifiers(binary(), String.t()) ::
          {:ok, [stated_identifier()]} | {:error, refusal()}
  def package_identifiers(bytes, name) do
    with {:ok, read} <- parse(bytes, name, &root/3, nil) do
      case read do
        "package" -> stated(bytes, name)
        other -> {:error, {:unreadable, name, {:not_a_package, other}}}
      end
    end
  end

  defp root({:startElement, _uri, name, _qname, _attributes}, _location, nil), do: folded(name)
  defp root(_event, _location, read), do: read

  @dublin_core ~c"http://purl.org/dc/elements/1.1/"

  defp stated(bytes, name) do
    state = %{identifiers: [], types: %{}, open: nil}

    with {:ok, read} <- parse(bytes, name, &identifying/3, state) do
      {:ok,
       read.identifiers
       |> Enum.reverse()
       |> Enum.map(fn {id, identifier} ->
         Map.put(identifier, :types, Enum.reverse(Map.get(read.types, id, [])))
       end)}
    end
  end

  defp identifying({:startElement, @dublin_core, ~c"identifier", _qname, attributes}, _, read) do
    open = %{
      kind: :identifier,
      id: attribute(attributes, "id"),
      scheme: attribute(attributes, "scheme"),
      text: []
    }

    %{read | open: open}
  end

  defp identifying({:startElement, _uri, ~c"meta", _qname, attributes}, _location, read) do
    with "identifier-type" <- attribute(attributes, "property"),
         "#" <> id <- attribute(attributes, "refines") do
      %{
        read
        | open: %{kind: :type, refines: id, scheme: attribute(attributes, "scheme"), text: []}
      }
    else
      _another_meta -> read
    end
  end

  defp identifying({:characters, text}, _location, %{open: %{} = open} = read),
    do: %{read | open: %{open | text: [open.text, to_string(text)]}}

  defp identifying({:endElement, @dublin_core, ~c"identifier", _qname}, _location, read) do
    %{id: id, scheme: scheme, text: text} = read.open
    identifier = %{value: text |> IO.iodata_to_binary() |> String.trim(), scheme: scheme}
    %{read | identifiers: [{id, identifier} | read.identifiers], open: nil}
  end

  defp identifying(
         {:endElement, _uri, ~c"meta", _qname},
         _location,
         %{open: %{kind: :type}} = read
       ) do
    %{refines: id, scheme: scheme, text: text} = read.open
    type = {scheme, text |> IO.iodata_to_binary() |> String.trim()}
    %{read | types: Map.update(read.types, id, [type], &[type | &1]), open: nil}
  end

  defp identifying(_event, _location, read), do: read

  defp package(location) do
    with {:ok, bytes} <- entry(location, @container, @structure),
         {:ok, named} <- parse(bytes, @container, &rootfile/3, []) do
      case Enum.reverse(named) do
        [path | _other_renditions] -> {:ok, path}
        [] -> {:error, {:unreadable, @container, :names_no_package}}
      end
    end
  end

  defp spine(location, package) do
    with {:ok, bytes} <- entry(location, package, @structure),
         {:ok, read} <- parse(bytes, package, &package_of/3, %{items: %{}, spine: []}) do
      ordered(read, package)
    end
  end

  defp ordered(%{items: items, spine: spine}, package) do
    Enum.reduce_while(Enum.reverse(spine), {:ok, []}, fn id, {:ok, so_far} ->
      case Map.fetch(items, id) do
        {:ok, href} -> {:cont, {:ok, [beside(package, href) | so_far]}}
        :error -> {:halt, {:error, {:unreadable, package, {:names_no_item, id}}}}
      end
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      refused -> refused
    end
  end

  defp beside(package, href) do
    path = href |> URI.parse() |> Map.get(:path) |> URI.decode()

    package
    |> Path.dirname()
    |> Path.join(path)
    |> Path.expand("/")
    |> String.trim_leading("/")
  end

  defp read_each(location, entries) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, so_far} ->
      case document(location, entry) do
        {:ok, text} -> {:cont, {:ok, [text | so_far]}}
        refused -> {:halt, refused}
      end
    end)
    |> case do
      {:ok, texts} -> {:ok, Enum.reverse(texts)}
      refused -> refused
    end
  end

  defp document(location, path) do
    state = %{text: [], skipping: 0, verbatim: 0}

    with {:ok, bytes} <- entry(location, path, @content),
         {:ok, %{text: text}} <- parse(bytes, path, &written/3, state) do
      {:ok, assembled(text)}
    end
  end

  defp assembled(chunks) do
    chunks
    |> Enum.reverse()
    |> Enum.chunk_by(fn {kind, _written} -> kind end)
    |> Enum.map_join("", fn [{kind, _first} | _rest] = run ->
      run |> Enum.map_join("", fn {_kind, written} -> written end) |> tidied(kind)
    end)
    |> String.trim()
  end

  defp entry(location, path, ceiling) do
    case Archive.read(location, path, ceiling) do
      {:ok, ""} -> {:error, {:no_entry, path}}
      {:ok, bytes} -> {:ok, bytes}
      {:error, refusal} -> {:error, {:unreadable, path, refusal}}
    end
  end

  defp parse(bytes, path, accumulate, state) do
    case Xml.read(bytes, accumulate, state) do
      {:ok, read} -> {:ok, read}
      {:error, refusal} -> {:error, {:unreadable, path, refusal}}
    end
  end

  defp rootfile({:startElement, _uri, name, _qname, attributes}, _location, named) do
    case {folded(name), attribute(attributes, "full-path")} do
      {"rootfile", path} when is_binary(path) -> [path | named]
      _another_element -> named
    end
  end

  defp rootfile(_event, _location, named), do: named

  defp package_of({:startElement, _uri, name, _qname, attributes}, _location, read) do
    case folded(name) do
      "item" ->
        with id when is_binary(id) <- attribute(attributes, "id"),
             href when is_binary(href) <- attribute(attributes, "href") do
          %{read | items: Map.put(read.items, id, href)}
        else
          _not_a_manifest_item -> read
        end

      "itemref" ->
        case attribute(attributes, "idref") do
          id when is_binary(id) -> %{read | spine: [id | read.spine]}
          nil -> read
        end

      _another_element ->
        read
    end
  end

  defp package_of(_event, _location, read), do: read

  @hidden ~w(head script style)

  @ends_a_line ~w(p div li h1 h2 h3 h4 h5 h6 tr blockquote pre figcaption
                  td th section article dd dt caption)

  @verbatim "pre"

  defp written({:startElement, _uri, name, _qname, _attributes}, _location, state) do
    case folded(name) do
      hidden when hidden in @hidden -> %{state | skipping: state.skipping + 1}
      @verbatim -> %{state | verbatim: state.verbatim + 1}
      "br" -> push(state, "\n")
      _shown -> state
    end
  end

  defp written({:endElement, _uri, name, _qname}, _location, state) do
    case folded(name) do
      hidden when hidden in @hidden ->
        %{state | skipping: state.skipping - 1}

      @verbatim ->
        state = %{state | verbatim: state.verbatim - 1}
        push(state, "\n\n")

      ends when ends in @ends_a_line ->
        push(state, "\n\n")

      _inline ->
        state
    end
  end

  defp written({:characters, written}, _location, %{skipping: 0} = state),
    do: push(state, as_written(state, written))

  defp written({:ignorableWhitespace, written}, _location, %{skipping: 0} = state),
    do: push(state, as_written(state, written))

  defp written(_event, _location, state), do: state

  defp as_written(%{verbatim: 0}, written),
    do: String.replace(to_string(written), ~r/[ \t\n\r\f]+/, " ")

  defp as_written(_listing, written), do: to_string(written)

  defp push(%{verbatim: 0} = state, written),
    do: %{state | text: [{:flowed, written} | state.text]}

  defp push(state, written), do: %{state | text: [{:verbatim, written} | state.text]}

  defp tidied(text, :verbatim), do: String.normalize(text, :nfc)

  defp tidied(text, :flowed) do
    text
    |> String.replace(~r/[ \t\x{00A0}]*\n[ \t\x{00A0}]*/u, "\n")
    |> String.replace(~r/[ \t]+/, " ")
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.normalize(:nfc)
  end

  defp folded(name), do: name |> to_string() |> String.downcase()

  defp attribute(attributes, wanted) do
    Enum.find_value(attributes, fn {_uri, _prefix, name, value} ->
      folded(name) == wanted and to_string(value)
    end)
  end
end
