defmodule Pluteus.Languages do
  @moduledoc """
  The languages a file's streams may name, and what each is called ([spec-10] §17.4).

  A container names a language by its three-letter code, of which some languages have two,
  and a person's preference names it by its [RFC5646] tag. `canonical/1` makes the two
  comparable.
  """

  alias Pluteus.Catalog.Resolution
  alias Pluteus.Registry

  @doc """
  Every language and its name, in order of name.
  """
  @spec all() :: [%{tag: String.t(), name: String.t()}]
  def all do
    listed()
    |> Enum.map(&%{tag: &1["tag"], name: &1["name"]})
    |> Enum.sort_by(& &1.name)
  end

  @doc """
  A language tag or a container's code as the shortest tag for its language, with any
  region or script it carries kept. One the list does not name is answered as it is.
  """
  @spec canonical(String.t()) :: String.t()
  def canonical(tag) do
    case parted(tag) do
      {%{"tag" => language}, []} -> language
      {%{"tag" => language}, rest} -> Enum.join([language | rest], "-")
      nil -> tag
    end
  end

  @doc """
  What a language is called in English, with any region or script after it. One the list
  does not name is called by its tag.
  """
  @spec name(String.t()) :: String.t()
  def name(tag) do
    case parted(tag) do
      {%{"name" => name}, []} -> name
      {%{"name" => name}, rest} -> "#{name} (#{Enum.join(rest, "-")})"
      nil -> tag
    end
  end

  @doc """
  Whether the list names a tag's language.
  """
  @spec known?(String.t()) :: boolean()
  def known?(tag), do: parted(tag) != nil

  @doc """
  Whether a language is within a range, however each is written. No language is within none.
  """
  @spec within?(String.t() | nil, String.t()) :: boolean()
  def within?(nil, _range), do: false
  def within?(tag, range), do: Resolution.matches?(canonical(tag), canonical(range))

  defp parted(tag) do
    [language | rest] = String.split(tag, "-")
    language = String.downcase(language)

    case Enum.find(listed(), &(&1["tag"] == language or language in &1["codes"])) do
      nil -> nil
      found -> {found, rest}
    end
  end

  defp listed, do: Map.fetch!(Registry.read("languages"), "languages")
end
