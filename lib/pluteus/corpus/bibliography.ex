defmodule Pluteus.Corpus.Bibliography do
  @moduledoc """
  What the household's copy of Open Library holds for an ISBN (spec-05 §9.3): the
  editions carrying it, and the works each belongs to.

  **A merged key is answered as what it became.** The publisher merges duplicate editions
  and works and keeps the old key as a redirect, so a work an edition names may be one
  since merged into another; the key answered is the one the redirects end at. A chain of
  redirects that returns to a key already passed through is the dump contradicting
  itself, and raises.

  An ISBN nothing in the copy carries is answered with nothing (§5.2).
  """

  alias Pluteus.Corpus.Repo

  @typedoc "An edition carrying an ISBN, and the works it belongs to, as current keys."
  @type edition :: %{String.t() => String.t() | [String.t()]}

  @doc """
  The editions carrying `isbn`, which must be in its thirteen-digit form, each with the
  works it belongs to, every key the one its redirects end at. Ordered by key, so the
  answer recorded for one snapshot reads the same each time it is asked.
  """
  @spec editions_with_isbn(String.t()) :: [edition()]
  def editions_with_isbn(isbn) do
    %{rows: rows} =
      Repo.query!("SELECT edition FROM open_library.edition_isbn WHERE isbn = $1", [isbn])

    rows
    |> Enum.map(fn [edition] -> current(edition) end)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(&%{"edition" => &1, "works" => works_of(&1)})
  end

  defp works_of(edition) do
    %{rows: rows} =
      Repo.query!("SELECT work FROM open_library.edition_work WHERE edition = $1", [edition])

    rows |> Enum.map(fn [work] -> current(work) end) |> Enum.uniq() |> Enum.sort()
  end

  defp current(key, passed \\ []) do
    if key in passed, do: raise("the redirects from #{List.last(passed)} return to #{key}")

    case Repo.query!("SELECT location FROM open_library.redirect WHERE key = $1", [key]) do
      %{rows: []} -> key
      %{rows: [[location]]} -> current(location, [key | passed])
    end
  end
end
