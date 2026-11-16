defmodule Pluteus.IsbnTest do
  @moduledoc """
  An ISBN is read to its thirteen-digit form and checked before it is used as a key
  (spec-05 §4.4). The ISBNs below are the ones the dev library's EPUBs state.
  """

  use ExUnit.Case, async: true

  alias Pluteus.Isbn

  describe "§4.4. An ISBN-13 checks modulo 10" do
    test "with or without the hyphens it is displayed with" do
      assert Isbn.form("978-1-098-15399-1") == {:ok, "9781098153991"}
      assert Isbn.form("9781098150624") == {:ok, "9781098150624"}
      assert Isbn.form("979-8-341-62219-7") == {:ok, "9798341622197"}
    end

    test "a check digit that does not agree is malformed" do
      assert Isbn.form("978-1-098-15399-2") == :malformed
    end
  end

  describe "§4.4. An ISBN-10 checks modulo 11, and is the same identifier as its ISBN-13" do
    test "read to the thirteen-digit form, its check digit computed again" do
      # The ten-digit form of 978-1-492-05220-3: its digits weighted ten down to two sum
      # to 171, which leaves 6 modulo 11, so the check digit is 5.
      assert Isbn.form("1-4920-5220-5") == {:ok, "9781492052203"}
    end

    test "X stands for ten" do
      assert Isbn.form("0-8044-2957-X") == {:ok, "9780804429573"}
      assert Isbn.form("0-8044-2957-x") == {:ok, "9780804429573"}
    end

    test "a check digit that does not agree is malformed" do
      assert Isbn.form("0-8044-2957-1") == :malformed
    end
  end

  test "any other length, or a character that is no digit, is malformed" do
    assert Isbn.form("97810981539") == :malformed
    assert Isbn.form("978109815399A") == :malformed
    assert Isbn.form("http://www.gutenberg.org/1342") == :malformed
  end

  describe "a value naming no scheme claims to be an ISBN by its prefix" do
    test "thirteen digits beginning with a prefix the EAN system gives to books" do
      assert Isbn.claims_13?("978-1-098-15399-1", ["978", "979"])
      assert Isbn.claims_13?("9798341622197", ["978", "979"])
    end

    test "claimed whether or not its check digit agrees, so a bad one is seen" do
      assert Isbn.claims_13?("978-1-098-15399-2", ["978", "979"])
    end

    test "anything else claims nothing" do
      refute Isbn.claims_13?("5012345678900", ["978", "979"])
      refute Isbn.claims_13?("1-4920-5220-5", ["978", "979"])
      refute Isbn.claims_13?("urn:uuid:3f0e8c1a-8f1d-4a1e-9c1e-2b3c4d5e6f70", ["978", "979"])
    end
  end
end
