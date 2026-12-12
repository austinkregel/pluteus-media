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

  # Seventy-three characters, fourteen of them spaces.
  @line String.duplicate("word ", 14) <> "and"

  describe "A.3.4. A text whose lines are set is set without breaking them again" do
    test "lines broken at seventy characters are set in a column as wide as the longest" do
      shorter = String.duplicate("word ", 13) |> String.trim_trailing()
      text = Enum.join([shorter, @line, "", shorter], "\n")

      assert String.length(@line) == 73

      assert max_width(Reading.prose_style(@held, text, :set)) ==
               "calc(73ch + 73 * 0.02em + 14 * 0.1em)"
    end

    test "a line longer than any measure wraps, and the rest keep their breaks" do
      %{"maximum" => longest_offered} = Preferences.domain("reading_measure")
      credits = String.duplicate("x", longest_offered + 1)
      text = Enum.join([@line, credits, @line], "\n")

      assert max_width(Reading.prose_style(@held, text, :set)) ==
               "calc(73ch + 73 * 0.02em + 14 * 0.1em)"
    end

    test "a line as long as the longest measure a person may choose is set whole" do
      %{"maximum" => longest_offered} = Preferences.domain("reading_measure")
      at_most = String.duplicate("x", longest_offered)

      assert max_width(Reading.prose_style(@held, at_most, :set)) ==
               "calc(#{longest_offered}ch + #{longest_offered} * 0.02em + 0 * 0.1em)"
    end

    test "lines no longer than the measure chosen, or none that fit any, are set at it" do
      %{"maximum" => longest_offered} = Preferences.domain("reading_measure")
      paragraph = String.duplicate("x", longest_offered + 1)

      assert max_width(Reading.prose_style(@held, "Short\nlines\nof verse", :set)) == "55ch"
      assert max_width(Reading.prose_style(@held, paragraph, :set)) == "55ch"
    end
  end

  describe "A.3.4. A text whose lines flow is set at the measure chosen" do
    test "however long its lines are" do
      text = Enum.join([@line, "", "Short", "", @line], "\n")

      assert max_width(Reading.prose_style(@held, text, :flowing)) == "55ch"
    end
  end
end
