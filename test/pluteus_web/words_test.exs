defmodule PluteusWeb.WordsTest do
  @moduledoc "Isolation of names and wording of dates."

  use ExUnit.Case, async: true

  alias PluteusWeb.Words

  describe "[spec-10] §7. A name is isolated" do
    test "between FIRST STRONG ISOLATE and POP DIRECTIONAL ISOLATE" do
      assert Words.isolated("שלום!") == <<0x2068::utf8>> <> "שלום!" <> <<0x2069::utf8>>
    end

    test "and nothing of the name itself is changed" do
      name = "Coheed & Cambria"

      assert name |> Words.isolated() |> String.slice(1..-2//1) == name
    end
  end

  describe "a size in bytes" do
    test "is said in the largest unit it fills, to one decimal below ten" do
      assert Words.size(0) == "0 bytes"
      assert Words.size(1) == "1 byte"
      assert Words.size(999) == "999 bytes"
      assert Words.size(1_000) == "1.0 kB"
      assert Words.size(9_640_000_000) == "9.6 GB"
      assert Words.size(955_400_000) == "955 MB"
      assert Words.size(12_345_000_000_000_000) == "12,345 TB"
    end

    test "is never rounded to a thousand of a unit, or to ten with a decimal" do
      assert Words.size(999_600_000) == "1.0 GB"
      assert Words.size(9_960) == "10 kB"
    end
  end

  describe "a date as stated" do
    test "is said at its own precision, and none is added" do
      assert Words.date("1943") == "1943"
      assert Words.date("1943-03") == "March 1943"
      assert Words.date("1943-03-14") == "14 March 1943"
      assert Words.date("0950-11-02") == "2 November 0950"
    end

    test "in no form a date is stated in raises" do
      assert_raise ArgumentError, fn -> Words.date("19x3") end
      assert_raise ArgumentError, fn -> Words.date("1943-13") end
      assert_raise ArgumentError, fn -> Words.date("1943-02-30") end
      assert_raise FunctionClauseError, fn -> Words.date("14/03/1943") end
    end
  end
end
