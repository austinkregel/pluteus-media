defmodule Pluteus.Corpus.Bibliography do
  @moduledoc """
  What the household's copy of Open Library holds for an ISBN (spec-05 §9.3): the
  editions carrying it, and the works each belongs to.

  **A merged key is answered as what it became.** The publisher merges duplicate editions
  and works and keeps the old key as a redirect, so a work an edition names may be one
  since merged into another; the key answered is the one the redirects end at. A chain of
  redirects that returns to a key already passed through, or reaches a location that is
  no key of its kind, is the dump contradicting itself, and raises.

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
    |> Enum.map(fn [edition] -> current(edition, :edition) end)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(&%{"edition" => &1, "works" => works_of(&1)})
  end

  defp works_of(edition) do
    %{rows: rows} =
      Repo.query!("SELECT work FROM open_library.edition_work WHERE edition = $1", [edition])

    rows |> Enum.map(fn [work] -> current(work, :work) end) |> Enum.uniq() |> Enum.sort()
  end

  defp current(key, kind, passed \\ []) do
    cond do
      key in passed ->
        raise "the redirects from #{List.last(passed)} return to #{key}"

      passed != [] and not key?(key, kind) ->
        raise "the redirect from #{hd(passed)} names #{inspect(key)}, which is no #{kind}"

      true ->
        case Repo.query!("SELECT location FROM open_library.redirect WHERE key = $1", [key]) do
          %{rows: []} -> key
          %{rows: [[location]]} -> current(location, kind, [key | passed])
        end
    end
  end

  defp key?(key, :edition), do: key =~ ~r/\A(OL[0-9]+M|ia:[A-Za-z0-9_.-]+)\z/
  defp key?(key, :work), do: key =~ ~r/\AOL[0-9]+W\z/
end
