defmodule Pluteus.Library.Surroundings do
  @moduledoc "What was read around the files of the library roots, remembered while a function runs."

  alias Pluteus.Library.Root

  @doc "Runs a function given the roots, each remembering what is read around its files until the function returns."
  @spec remembered([Root.t()], ([Root.t()] -> result)) :: result when result: term()
  def remembered(roots, fun) do
    table = :ets.new(__MODULE__, [:public, read_concurrency: true])

    try do
      fun.(Enum.map(roots, &%{&1 | surroundings: table}))
    after
      :ets.delete(table)
    end
  end

  @doc "What a function reads around a root's files, read once where the root remembers."
  @spec once(Root.t() | Path.t(), term(), (-> read)) :: read when read: term()
  def once(%Root{surroundings: table, name: name}, what, read) when table != nil do
    case :ets.lookup(table, {name, what}) do
      [{_key, known}] ->
        known

      [] ->
        known = read.()
        :ets.insert(table, {{name, what}, known})
        known
    end
  end

  def once(_forgetful, _what, read), do: read.()
end
