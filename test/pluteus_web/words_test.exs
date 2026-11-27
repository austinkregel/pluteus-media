defmodule PluteusWeb.WordsTest do
  @moduledoc """
  A name set among the interface's own words is isolated from them ([spec-10] §7).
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
end
