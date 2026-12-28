defmodule Pluteus.Design.TiersTest do
  @moduledoc "The design lint: templates and components name only sys tokens, and their classes meet the forced-colours, target and width rules."

  use ExUnit.Case, async: true

  alias Pluteus.Design.Tokens

  @sources ["lib/pluteus_web/**/*.{ex,heex}", "assets/css/app.css"]

  describe "A.1.4. Only sys is referenced outside the token layer" do
    test "A.1.4 no template or component names a primitive" do
      for {file, line, class} <- findings(primitive_classes()) do
        flunk("#{file}:#{line} names the primitive `#{class}`; A.1.4 admits only sys")
      end
    end

    test "no template or component names a primitive's variable" do
      variables =
        ~w(--color-grey- --color-hue- --color-ink- --color-signal- --color-orchid- --color-tint-
           var(--base-)

      for {file, line, class} <- findings(variables) do
        flunk("#{file}:#{line} reaches #{class} directly; A.1.4 admits only sys")
      end
    end

    test "the search finds the sources it is meant to" do
      assert Enum.count_until(sources(), 6) == 6
      assert Enum.any?(sources(), &String.ends_with?(&1, "app.css"))
      assert Enum.any?(sources(), &String.ends_with?(&1, ".heex"))
    end

    test "a primitive written in a class is caught and a role is not" do
      assert [_ | _] = offences(~s(<div class="bg-grey-03">), primitive_classes())
      assert [] = offences(~s(<div class="bg-surface-raised">), primitive_classes())
    end
  end

  describe "A.1.5 rule 1. A surface has no engaged state" do
    test "no control takes a surface role for the rung it engages to" do
      for {file, line, class} <- findings(["hover:bg-surface-", "focus:bg-surface-"]) do
        flunk(
          "#{file}:#{line} engages to #{class}. A surface is the ground a region sits " <>
            "on and carries no state; the rung a control engages to is " <>
            "sys.color.fill.subtle-strong"
        )
      end
    end

    test "a surface engaged to is caught and a fill rung is not" do
      needles = ["hover:bg-surface-", "focus:bg-surface-"]

      assert [_ | _] = offences(~s(<a class="hover:bg-surface-overlay">), needles)
      assert [] = offences(~s(<a class="hover:bg-fill-subtle-strong">), needles)
    end
  end

  describe "A.2.7. What is drawn on a solid draws its own pair under forced colours" do
    @solid ~r/(?:^|\s)bg-(?:class-[a-z]+|status-[a-z]+|chart-[a-z]+|fill-solid)(?:\s|$)/

    test "every class string with a solid ground opts out of the adjustment" do
      for path <- sources(),
          String.ends_with?(path, [".ex", ".heex"]),
          {line, number} <- Enum.with_index(String.split(File.read!(path), "\n"), 1),
          class <- Regex.scan(~r/"([^"]*)"/, line, capture: :all_but_first) |> List.flatten(),
          class =~ @solid,
          not String.contains?(class, "forced-color-adjust-none") do
        flunk(
          "#{Path.relative_to(path, File.cwd!())}:#{number} draws on a solid without " <>
            "forced-color-adjust-none, so its words vanish into the plate: #{class}"
        )
      end
    end

    @inline_solid ~r/background(?:-color)?:\s*var\(--sys-color-(?:class|status|chart|fill-solid)/

    test "no inline style sets a solid ground the scan cannot see" do
      for path <- sources(),
          String.ends_with?(path, [".ex", ".heex"]),
          {line, number} <- Enum.with_index(String.split(File.read!(path), "\n"), 1),
          line =~ @inline_solid do
        flunk(
          "#{Path.relative_to(path, File.cwd!())}:#{number} sets a solid ground in an inline " <>
            "style, where the forced-colours scan does not reach; draw it with its utility: " <>
            String.trim(line)
        )
      end
    end

    test "an inline solid ground is caught and an inline surface is not" do
      assert "background-color: var(--sys-color-status-error);" =~ @inline_solid
      assert ~S|background: var(--sys-color-class-#{class})| =~ @inline_solid
      refute "background-color: var(--sys-color-surface-base);" =~ @inline_solid
    end

    test "a solid ground is caught and a solid hover rung or an accent is not" do
      assert "bg-class-audio text-on-class" =~ @solid
      assert "rounded bg-status-error px-2" =~ @solid
      assert "h-full bg-chart-page" =~ @solid
      refute "hover:bg-fill-solid-strong" =~ @solid
      refute "w-24 accent-fill-solid" =~ @solid
    end
  end

  describe "A.4.2. A slider is a target, so it reaches the touch floor" do
    @range ~r/<input\b[^>]*\btype="range"[^>]*>/s

    test "every range input asks for min-h-target-touch" do
      for {path, input} <- ranges(), not (input =~ ~r/class=[^>]*\bmin-h-target-touch\b/s) do
        flunk(
          "#{Path.relative_to(path, File.cwd!())} draws a range below the touch floor: " <>
            input
        )
      end
    end

    test "the scan finds the ranges it is meant to" do
      assert Enum.count_until(ranges(), 7) == 7
      assert [_ | _] = Regex.scan(@range, ~s(<input\n  type="range"\n  class="w-24"\n/>))
    end
  end

  describe "A.3.4. A maximum width is one the token layer registers" do
    @max_width ~r/\bmax-w-([a-z0-9]+)\b/
    @keywords ~w(measure none full min max fit px)

    test "no template asks for a width the theme does not hold" do
      for path <- sources(),
          String.ends_with?(path, [".ex", ".heex"]),
          [_class, name] <- Regex.scan(@max_width, File.read!(path)),
          name not in @keywords do
        flunk(
          "#{Path.relative_to(path, File.cwd!())} asks for max-w-#{name}, which the theme " <>
            "does not register, so it limits nothing"
        )
      end
    end

    test "the scan finds a named width and passes the registered one" do
      assert [[_, "3xl"]] = Regex.scan(@max_width, ~s(class="mx-auto max-w-3xl"))
      assert [[_, "measure"]] = Regex.scan(@max_width, ~s(class="max-w-measure"))
      assert [] = Regex.scan(@max_width, ~s(class="max-w-[48rem]"))
    end
  end

  defp ranges do
    for path <- sources(),
        String.ends_with?(path, [".ex", ".heex"]),
        [input] <- Regex.scan(@range, File.read!(path)) do
      {path, input}
    end
  end

  defp primitive_classes do
    names =
      Tokens.all()
      |> Map.keys()
      |> Enum.filter(&String.starts_with?(&1, "base."))
      |> Enum.map(fn path -> path |> String.split(".") |> Enum.drop(1) |> Enum.join("-") end)

    for prefix <- ~w(bg text border fill stroke ring decoration accent divide outline),
        name <- names do
      "#{prefix}-#{name}"
    end
  end

  defp sources do
    Enum.flat_map(@sources, fn pattern -> Path.wildcard(Path.join(File.cwd!(), pattern)) end)
  end

  defp findings(needles) do
    for path <- sources(),
        {line, number} <- Enum.with_index(String.split(File.read!(path), "\n"), 1),
        needle <- offences(line, needles) do
      {Path.relative_to(path, File.cwd!()), number, needle}
    end
  end

  defp offences(line, needles) do
    quoted = Regex.scan(~r/"([^"]*)"/, line, capture: :all_but_first) |> List.flatten()

    for needle <- needles, Enum.any?(quoted, &String.contains?(&1, needle)), do: needle
  end
end
