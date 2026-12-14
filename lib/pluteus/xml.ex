defmodule Pluteus.Xml do
  @moduledoc """
  Reading XML that came from outside the household (spec-04 §11).

  Documents read here come from outside the household: a metadata sidecar from the inbox,
  a publication's own package document.

    * Nothing the document names is opened. A document that names anything outside
      itself is refused. An external entity or an external DTD names a file or a host,
      and the refusal names what it reached for. The one exception is a
      doctype naming a W3C XHTML definition listed by the ingest registry, which is read
      without being fetched.
    * An entity is not expanded beyond the recursion limit.
    * The parse runs under a deadline.

  The bytes handed in are bounded by the caller. The recursion limit does not bound the
  number of references to an entity.

  What is accumulated is decided by the caller. This module reads no particular element
  shape.
  """

  alias Pluteus.Ingest.Registry

  # No format read here nests entities. xmerl refuses nesting deeper than this.
  @recurse_limit 2

  # Parse deadline, in milliseconds.
  @deadline 5_000

  @typedoc """
  Why a document could not be read: it named a resource outside itself, naming which, or
  it would not parse. The parser's complaint is kept as text, cut to 500 characters.
  """
  @type refusal ::
          {:names_outside_itself, [String.t()]}
          | {:unparseable, String.t()}
          | {:timed_out, pos_integer()}

  @doc """
  Folds a document's events into the caller's state.

  The event function is called with xmerl's own event, its location and the state, as
  `:xmerl_sax_parser` calls one. Events that name something outside the document are not
  passed to it; they produce a refusal.
  """
  @spec read(binary(), (term(), term(), state -> state), state) ::
          {:ok, state} | {:error, refusal()}
        when state: term()
  def read(bytes, accumulate, state) when is_binary(bytes) and is_function(accumulate, 3) do
    task = Task.async(fn -> parse(bytes, accumulate, state) end)

    case Task.yield(task, @deadline) || Task.shutdown(task, :brutal_kill) do
      {:ok, answer} -> answer
      nil -> {:error, {:timed_out, @deadline}}
    end
  end

  defp parse(bytes, accumulate, state) do
    options = [
      {:event_fun, watching(accumulate, Registry.published_dtds())},
      {:event_state, {[], state}},
      {:external_entities, :none},
      {:entity_recurse_limit, @recurse_limit}
    ]

    case :xmerl_sax_parser.stream(bytes, options) do
      {:ok, {[_named | _more] = named, _theirs}, _trailing} ->
        {:error, {:names_outside_itself, Enum.reverse(named)}}

      {:ok, {[], theirs}, _trailing} ->
        {:ok, theirs}

      refused ->
        {:error, {:unparseable, refused |> inspect() |> String.slice(0, 500)}}
    end
  end

  # A declared external entity, and a doctype naming a system identifier, each name
  # something outside the document. Neither is resolved; the identifier is kept for the
  # refusal. A doctype naming one of the W3C's XHTML definitions is read, and not fetched.
  defp watching(accumulate, published) do
    fn event, location, {outside, theirs} ->
      case named_outside(event, published) do
        nil -> {outside, accumulate.(event, location, theirs)}
        system -> {[system | outside], theirs}
      end
    end
  end

  defp named_outside({:externalEntityDecl, _name, _public, system}, _published),
    do: to_string(system)

  defp named_outside({:startDTD, _name, _public, system}, published) when system != [] do
    named = to_string(system)
    if named in published, do: nil, else: named
  end

  defp named_outside(_theirs_to_answer, _published), do: nil
end
