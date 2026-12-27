defmodule Pluteus.Library.Neighbours do
  @moduledoc "The files a walk found around each file of a library root, and a digest that changes when they do."

  @typedoc "Every file of one walk by its directory, and every directory by the one it is in."
  @type t :: %{files: %{Path.t() => [tuple()]}, within: %{Path.t() => [Path.t()]}}

  @doc "The neighbours in one walk of a root."
  @spec of(%{candidates: [{String.t(), File.Stat.t()}], held_back: [{String.t(), atom()}]}) :: t()
  def of(%{candidates: candidates, held_back: held_back}) do
    found = for {relative, stat} <- candidates, do: {relative, stat.size, stat.mtime}
    files = Enum.group_by(found ++ held_back, &(&1 |> elem(0) |> Path.dirname()))

    within =
      files
      |> Map.keys()
      |> Enum.flat_map(&above/1)
      |> Enum.uniq()
      |> List.delete(".")
      |> Enum.group_by(&Path.dirname/1)

    %{files: files, within: within}
  end

  @doc "A digest of a file's path, the files in its directory, in every one above it and beneath its own, and a term that also decides it."
  @spec digest(t(), String.t(), term()) :: String.t()
  def digest(neighbours, relative, also) do
    directory = Path.dirname(relative)
    beneath = if directory == ".", do: [], else: beneath(neighbours, directory)
    around = for at <- Enum.uniq(above(directory) ++ beneath), do: {at, neighbours.files[at]}

    :sha256
    |> :crypto.hash(:erlang.term_to_binary({also, relative, around}))
    |> Base.encode16(case: :lower)
  end

  defp beneath(neighbours, directory) do
    neighbours.within
    |> Map.get(directory, [])
    |> Enum.sort()
    |> Enum.flat_map(&[&1 | beneath(neighbours, &1)])
  end

  defp above("."), do: ["."]
  defp above(directory), do: ["." | directory |> Path.split() |> Enum.scan(&Path.join(&2, &1))]
end
