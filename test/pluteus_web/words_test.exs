defmodule PluteusWeb.WordsTest do
  @moduledoc """
  A name set among the interface's own words is isolated from them ([spec-10] §7), and a
  date is said in words at the precision it was stated at.
  """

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
