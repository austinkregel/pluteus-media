defmodule Pluteus.LanguagesTest do
  use ExUnit.Case, async: true

  alias Pluteus.Languages

  test "a container's code and a tag are one language" do
    assert Languages.canonical("eng") == "en"
    assert Languages.canonical("en") == "en"
    assert Languages.canonical("ENG") == "en"
  end

  test "both codes of a language that has two are the language" do
    assert Languages.canonical("dut") == "nl"
    assert Languages.canonical("nld") == "nl"
    assert Languages.name("fre") == Languages.name("fra")
  end

  test "a region or a script is kept" do
    assert Languages.canonical("por-BR") == "pt-BR"
    assert Languages.name("pt-BR") == "Portuguese (BR)"
  end

  test "a language with no shorter tag keeps its three letters" do
    assert Languages.canonical("haw") == "haw"
    assert Languages.name("haw") == "Hawaiian"
  end

  test "a language the list does not name is answered as it is written" do
    assert Languages.canonical("qtx") == "qtx"
    assert Languages.name("qtx") == "qtx"
  end

  test "a language is within a range however each is written" do
    assert Languages.within?("eng", "en")
    assert Languages.within?("en-GB", "eng")
    refute Languages.within?("en", "en-GB")
    refute Languages.within?("fre", "en")
    refute Languages.within?(nil, "en")
  end

  test "every language has a tag of its own and a name" do
    all = Languages.all()

    assert length(Enum.uniq_by(all, & &1.tag)) == length(all)
    assert Enum.all?(all, &(&1.name != ""))
    assert %{tag: "ja", name: "Japanese"} in all
  end
end
