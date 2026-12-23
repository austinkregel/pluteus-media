defmodule Pluteus.Xml do
  @moduledoc "Reads XML from outside the household, refusing any document that names what is outside it."

  alias Pluteus.Ingest.Registry

  @recurse_limit 2

  @deadline 5_000

  @typedoc "Why a document could not be read."
  @type refusal ::
          {:names_outside_itself, [String.t()]}
          | {:unparseable, non_neg_integer(), term()}
          | {:timed_out, pos_integer()}

  @doc "Folds a document's events into the caller's state."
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

      {tag, {_location, _entity, line}, reason, _end_tags, _state}
      when is_atom(tag) and is_integer(line) ->
        {:error, {:unparseable, line, reason}}
    end
  end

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
