defmodule PluteusWeb.Surfaces.ReadingTest do
  @moduledoc """
  How long-form text is set ([ANNEX-A] A.3.4, A.3.6): the measure a column is given for
  the text it sets.
  """

  use ExUnit.Case, async: true

  alias Pluteus.Preferences.Registry, as: Preferences
  alias PluteusWeb.Surfaces.Reading

  @held Map.merge(Preferences.defaults(), %{
          "reading_measure" => "55",
          "reading_letter_spacing" => "0.02",
          "reading_word_spacing" => "0.1"
        })

  defp max_width(style) do
    [_whole, width] = Regex.run(~r/max-width: ([^;]+);/, style)
    width
  end

  describe "A.3.4. A text that breaks its own lines is set without breaking them again" do
    test "lines broken at seventy characters are set in a column as wide as the longest" do
      line = String.duplicate("word ", 14) |> String.trim_trailing()
      longest = line <> " and"
      text = Enum.join([line, longest, "", line], "\n")

      assert String.length(longest) == 73

      assert max_width(Reading.prose_style(@held, text)) ==
               "calc(73ch + 73 * 0.02em + 14 * 0.1em)"
    end

    test "lines that are whole paragraphs are set at the measure chosen" do
      paragraph = String.duplicate("a paragraph runs on ", 20)

      assert max_width(Reading.prose_style(@held, paragraph <> "\n\n" <> paragraph)) ==
               "55ch"
    end

    test "lines shorter than the measure chosen are set at it" do
      assert max_width(Reading.prose_style(@held, "Short\nlines\nof verse")) == "55ch"
    end

    test "a line as long as the longest measure a person may choose is set whole" do
      %{"maximum" => longest_offered} = Preferences.domain("reading_measure")
      at_most = String.duplicate("x", longest_offered)
      beyond = String.duplicate("x", longest_offered + 1)

      assert max_width(Reading.prose_style(@held, at_most)) ==
               "calc(#{longest_offered}ch + #{longest_offered} * 0.02em + 0 * 0.1em)"

      assert max_width(Reading.prose_style(@held, beyond)) == "55ch"
    end
  end
end
