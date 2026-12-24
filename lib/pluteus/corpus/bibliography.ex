defmodule Pluteus.Corpus.Bibliography do
  @moduledoc "The editions carrying an ISBN in the Open Library copy, and the works they belong to."

  alias Pluteus.Corpus.Repo

  @typedoc "An edition carrying an ISBN, and the works it belongs to, as current keys."
  @type edition :: %{String.t() => String.t() | [String.t()]}

  @doc "The editions carrying an ISBN, each with its works, ordered by key."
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
